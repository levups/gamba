# frozen_string_literal: true

module Gamba
  module TrueType
    # The parts of OpenType's GSUB and GPOS tables (OpenType specification, "OpenType Layout") Gamba applies on
    # request, for the font's Latin script: ligatures (GSUB lookup type 4), pair kerning (GPOS lookup type 2), and
    # features that swap one glyph for another (GSUB lookup type 1), such as tabular figures (tnum) or small
    # capitals (smcp).
    class OpenTypeLayout
      SINGLE_SUBSTITUTION = 1
      LIGATURE_SUBSTITUTION = 4
      GSUB_EXTENSION = 7
      PAIR_ADJUSTMENT = 2
      GPOS_EXTENSION = 9
      X_ADVANCE = 0x0004
      PREFERRED_SCRIPTS = ["latn", "DFLT"].freeze
      # Features with lookups of their own kind; any other tag names a feature of single substitutions.
      SHAPING_FEATURES = ["liga", "kern"].freeze
      # Glyph indices are 16-bit: a coverage table naming more glyphs than that repeats or overlaps its ranges.
      MAXIMUM_COVERED_GLYPHS = 0x10000
      # The glyphs all the coverage tables a font's features read may name together, plus a few per byte of its
      # layout tables: a large font reads large tables, while a small crafted one pointing many lookups or subtables
      # at one large coverage would otherwise take hours to read. The ceiling, a second or so of reading, is
      # above the 5.3 million glyphs DecoType Nastaleeq's 15 MB GPOS reads for kern. Pair sets are charged as text
      # meets them, a glyph per record, so kerning raises mid-document on a font whose tables come near the ceiling:
      # none of the 482 fonts with GPOS in macOS and the corpus does, every pair set read.
      COVERED_GLYPHS_BUDGET = 0x100000
      COVERED_GLYPHS_PER_TABLE_BYTE = 4
      COVERED_GLYPHS_CEILING = 0x800000
      # A range of a coverage or class definition, or a ligature, costs three glyphs on top of its own, empty or not.
      GLYPHS_PER_RANGE = 3

      # Each character's glyph, single substitutions applied: the font's own map without them.
      attr_reader :glyph_by_code

      def initialize(file, features)
        @file = file
        @features = features.map(&:to_s)
        table_bytes = ["GSUB", "GPOS"].sum { |tag| file.table(tag)&.bytesize.to_i }
        @covered_glyphs_left = [COVERED_GLYPHS_BUDGET + (COVERED_GLYPHS_PER_TABLE_BYTE * table_bytes), COVERED_GLYPHS_CEILING].min
        @pair_sets_by_record_layout = Hash.new { |by_layout, layout| by_layout[layout] = {} }
        @glyph_by_code, @ligature_glyph_by_code, @substitute_by_ligature = read_single_substitutions
        @ligatures_by_first_glyph = read_ligatures
        @pair_lookups = read_pair_lookups
        @kerning_by_pair = {}
      rescue *File::MALFORMED_FONT_ERRORS => exception
        raise Error, "Malformed font: #{exception.message}"
      end

      # Glyphs and the characters each stands for, ligatures applied: [[glyph, code or [code, …]], …], a glyph
      # standing for one character carrying its code alone, as unshaped text does.
      def shape(codes)
        shaped = []
        each_glyph(codes) { |glyph, index, length| shaped << [glyph, self.class.cluster_codes(codes, index, length)] }
        shaped
      end

      def self.cluster_codes(codes, index, length)
        (length == 1) ? codes[index] : codes[index, length]
      end

      # Each glyph, ligatures applied, with the index of its first character and how many it stands for. Text is
      # measured word by word: this builds nothing for the glyphs of a word.
      def each_glyph(codes)
        glyph_by_code = @glyph_by_code
        ligature_glyph_by_code = @ligature_glyph_by_code
        index = 0
        while index < codes.size
          glyph = glyph_by_code[codes[index]]
          first_glyph = ligature_glyph_by_code.equal?(glyph_by_code) ? glyph : ligature_glyph_by_code[codes[index]]
          ligature = ligature_at(codes, index, first_glyph, ligature_glyph_by_code)
          if ligature
            length = ligature[0].size + 1
            yield @substitute_by_ligature.fetch(ligature[1]) { in_font(ligature[1]) }, index, length
          else
            length = 1
            yield glyph, index, length
          end
          index += length
        end
      end

      # The horizontal advance adjustment between two glyphs, in font units, or nil. Each pair is read from the
      # font once: a document kerns the same pairs over and over.
      def kerning(left, right)
        pair = (left << 16) | right
        adjustment = @kerning_by_pair.fetch(pair) { @kerning_by_pair[pair] = pair_adjustment(left, right) || false }
        adjustment || nil
      end

      private

      # The longest ligature starting with this glyph whose other components follow it: [components, glyph].
      def ligature_at(codes, index, glyph, glyph_by_code)
        @ligatures_by_first_glyph[glyph]&.find do |components, _ligature_glyph|
          next false if index + components.size >= codes.size

          matched = 0
          matched += 1 while matched < components.size && glyph_by_code[codes[index + 1 + matched]] == components[matched]
          matched == components.size
        end
      end

      # Pairs are read from the table as text meets them, so a malformed one raises while the text is laid out.
      def pair_adjustment(left, right)
        @pair_lookups.each do |lookup|
          adjustment = lookup.call(left, right)
          return adjustment if adjustment
        end
        nil
      rescue *File::MALFORMED_FONT_ERRORS => exception
        raise Error, "Malformed font: #{exception.message}"
      end

      # The requested features' single substitution lookups (OpenType specification, GSUB lookup type 1), applied
      # in the order of the font's lookup list, as a shaping engine applies them: the glyph of each character, all
      # lookups applied; the glyph ligatures match, only the lookups before the first liga lookup applied; and what
      # each ligature glyph becomes in the lookups after it. A feature whose lookups do more than swap glyphs, such
      # as frac, applies none of them.
      def read_single_substitutions
        glyph_by_code = @file.glyph_by_code
        table = @file.table("GSUB")
        single_features = @features - SHAPING_FEATURES
        return [glyph_by_code, glyph_by_code, {}] if table.nil? || single_features.empty?

        lookup_indices = single_features.flat_map do |tag|
          indices = feature_lookup_indices(table, tag)
          (indices.all? { |index| [SINGLE_SUBSTITUTION, nil].include?(lookup_type(table, index)) }) ? indices : []
        end
        lookup_indices.sort!
        # Lookup records naming the same lookup table are read once.
        lookup_indices.uniq! { |index| lookup_offset(table, index) }
        # Single lookups between two ligature lookups, which no font we know of has, apply after all ligatures.
        first_ligature_lookup = feature_lookup_indices(table, "liga").select { |index| lookup_type(table, index) == LIGATURE_SUBSTITUTION }.min if @features.include?("liga")
        before, after = lookup_indices.partition { |index| first_ligature_lookup.nil? || index < first_ligature_lookup }
        after_by_glyph = composed_substitutions(table, after)
        before_by_glyph = composed_substitutions(table, before)
        final_by_glyph = after_by_glyph.merge(before_by_glyph.transform_values { |glyph| after_by_glyph.fetch(glyph, glyph) })
        substituted = substituted_glyphs(glyph_by_code, final_by_glyph)
        matched = after_by_glyph.empty? ? substituted : substituted_glyphs(glyph_by_code, before_by_glyph)
        [substituted, matched, after_by_glyph.transform_values { |glyph| in_font(glyph) }]
      end

      # The glyph each glyph becomes through these lookups, composed from the last one back, so that a glyph takes
      # one fetch however many lookups apply.
      def composed_substitutions(table, lookup_indices)
        final_by_glyph = {}
        lookup_indices.reverse_each do |index|
          final_by_glyph.merge!(single_substitutions(table, index).transform_values { |glyph| final_by_glyph.fetch(glyph, glyph) })
        end
        final_by_glyph
      end

      def substituted_glyphs(glyph_by_code, final_by_glyph)
        return glyph_by_code if final_by_glyph.empty?

        # Filled as text meets each code: a few bytes of cmap may map every code point, and each document builds this.
        Hash.new do |substituted, code|
          glyph = glyph_by_code[code]
          substituted[code] = glyph.zero? ? glyph : in_font(final_by_glyph.fetch(glyph, glyph))
        end
      end

      # A substitute past the font's last glyph draws .notdef.
      def in_font(glyph)
        (glyph < @file.glyph_count) ? glyph : 0
      end

      # The glyph each glyph becomes in one lookup: in the first of its subtables whose coverage names it.
      def single_substitutions(table, lookup_index)
        substitutions = {}
        lookup_subtables(table, lookup_index, SINGLE_SUBSTITUTION, GSUB_EXTENSION).each do |subtable|
          format, coverage_offset = table.unpack("@#{subtable} n2")
          coverage = coverage_index(table, subtable + coverage_offset)
          case format
          when 1
            delta = table.unpack1("@#{subtable + 4} n")
            coverage.each_key { |glyph| substitutions[glyph] ||= (glyph + delta) & 0xFFFF }
          when 2
            count = table.unpack1("@#{subtable + 4} n")
            spend(count)
            substitutes = table.unpack("@#{subtable + 6} n#{count}")
            raise Error, "Malformed font: a single substitution lists fewer glyphs than it covers" if substitutes.compact.size < count || coverage.each_value.any? { _1 >= count }

            coverage.each { |glyph, index| substitutions[glyph] ||= substitutes[index] }
          end
        end
        substitutions
      end

      def read_ligatures
        table = @file.table("GSUB")
        return {} unless table && @features.include?("liga")

        ligatures = Hash.new { |hash, glyph| hash[glyph] = [] }
        lookups(table, "liga", LIGATURE_SUBSTITUTION, GSUB_EXTENSION).each do |subtable|
          next unless table.unpack1("@#{subtable} n") == 1

          coverage = coverage_glyphs(table, subtable + table.unpack1("@#{subtable + 2} n"))
          set_count = table.unpack1("@#{subtable + 4} n")
          spend(set_count)
          table.unpack("@#{subtable + 6} n#{set_count}").each_with_index do |set_offset, index|
            set = subtable + set_offset
            ligature_count = table.unpack1("@#{set} n")
            spend(ligature_count * GLYPHS_PER_RANGE)
            table.unpack("@#{set + 2} n#{ligature_count}").each do |ligature_offset|
              ligature = set + ligature_offset
              glyph, component_count = table.unpack("@#{ligature} n2")
              spend(component_count)
              ligatures[coverage[index]] << [table.unpack("@#{ligature + 4} n#{component_count - 1}"), glyph]
            end
          end
        end
        ligatures.transform_values { |list| list.sort_by { |components, _glyph| -components.size } }
      end

      def read_pair_lookups
        table = @file.table("GPOS")
        return [] unless table && @features.include?("kern")

        coverage_by_offset = {}
        class_definition_by_offset = {}
        lookups(table, "kern", PAIR_ADJUSTMENT, GPOS_EXTENSION).filter_map { pair_lookup(table, _1, coverage_by_offset, class_definition_by_offset) }
      end

      def pair_lookup(table, subtable, coverage_by_offset, class_definition_by_offset)
        format, coverage_offset, first_format, second_format = table.unpack("@#{subtable} n4")
        return unless (first_format & X_ADVANCE).nonzero?

        coverage = shared(coverage_by_offset, subtable + coverage_offset) { coverage_index(table, _1) }
        advance_position = 2 * (first_format & (X_ADVANCE - 1)).digits(2).count(1)
        record_size = 2 * (first_format.digits(2).count(1) + second_format.digits(2).count(1))
        case format
        when 1
          set_count = table.unpack1("@#{subtable + 8} n")
          spend(set_count)
          set_offsets = table.unpack("@#{subtable + 10} n#{set_count}")
          pair_sets = @pair_sets_by_record_layout[[record_size, advance_position]]
          lambda do |left, right|
            index = coverage[left]
            next unless index

            set = subtable + set_offsets[index]
            (pair_sets[set] ||= pair_set(table, set, record_size, advance_position))[right]
          end
        when 2
          first_classes = shared(class_definition_by_offset, subtable + table.unpack1("@#{subtable + 8} n")) { class_definition(table, _1) }
          second_classes = shared(class_definition_by_offset, subtable + table.unpack1("@#{subtable + 10} n")) { class_definition(table, _1) }
          _first_count, second_count = table.unpack("@#{subtable + 12} n2")
          lambda do |left, right|
            next unless coverage[left]

            record = (first_classes[left] * second_count) + second_classes[right]
            table.unpack1("@#{subtable + 16 + (record * record_size) + advance_position} s>").then { |adjustment| adjustment.zero? ? nil : adjustment }
          end
        end
      end

      # A pair set's advance adjustments by second glyph, read as text first meets its first glyph, and charged then,
      # once: subtables sharing it share its index. The first record naming a glyph wins, as a scan of the set finds it.
      def pair_set(table, set, record_size, advance_position)
        count = table.unpack1("@#{set} n")
        raise Error, "Malformed font: a pair set lies outside its table" if set + 2 + (count * (record_size + 2)) > table.bytesize

        spend(count)
        record = "n x#{advance_position} s> x#{record_size - advance_position - 2}"
        table.unpack("@#{set + 2} #{record * count}").each_slice(2).reverse_each.to_h
      end

      # Subtables of the lookups a feature uses for the preferred script's default language, of the given type.
      def lookups(table, feature_tag, type, extension_type)
        feature_lookup_indices(table, feature_tag).flat_map { |index| lookup_subtables(table, index, type, extension_type) }.uniq
      end

      # Indices of the lookups a feature uses for the preferred script's default language, without repeats.
      def feature_lookup_indices(table, feature_tag)
        script_list, feature_list = table.unpack("@4 n2")
        feature_indices = default_language_features(table, script_list)
        feature_count = table.unpack1("@#{feature_list} n")
        feature_indices.uniq.flat_map do |feature_index|
          next [] if feature_index >= feature_count

          tag, offset = table.unpack("@#{feature_list + 2 + (feature_index * 6)} a4 n")
          next [] unless tag == feature_tag

          feature = feature_list + offset
          lookup_count = table.unpack1("@#{feature + 2} n")
          spend(lookup_count)
          table.unpack("@#{feature + 4} n#{lookup_count}")
        end.uniq
      end

      # A lookup's type, the type its extension subtables wrap for an extension lookup, or nil for a lookup without
      # subtables, which the specification allows and which changes nothing.
      def lookup_type(table, lookup_index)
        lookup = lookup_offset(table, lookup_index)
        type, _flags, subtable_count = table.unpack("@#{lookup} n3")
        return if subtable_count.zero?
        return type unless type == GSUB_EXTENSION

        table.unpack1("@#{lookup + table.unpack1("@#{lookup + 6} n") + 2} n")
      end

      def lookup_offset(table, lookup_index)
        lookup_list = table.unpack1("@8 n")
        raise Error, "Malformed font: lookup #{lookup_index} is missing" if lookup_index >= table.unpack1("@#{lookup_list} n")

        lookup_list + table.unpack1("@#{lookup_list + 2 + (lookup_index * 2)} n")
      end

      # The subtables of one lookup, of the given type, extension subtables resolved.
      def lookup_subtables(table, lookup_index, type, extension_type)
        lookup = lookup_offset(table, lookup_index)
        lookup_type, _flags, subtable_count = table.unpack("@#{lookup} n3")
        spend(subtable_count)
        table.unpack("@#{lookup + 6} n#{subtable_count}").filter_map do |offset|
          subtable = lookup + offset
          if lookup_type == extension_type
            actual_type, extension_offset = table.unpack("@#{subtable + 2} n N")
            subtable + extension_offset if actual_type == type
          elsif lookup_type == type
            subtable
          end
        end.uniq
      end

      def default_language_features(table, script_list)
        script_count = table.unpack1("@#{script_list} n")
        offset_by_tag = Array.new(script_count) { |script_index| table.unpack("@#{script_list + 2 + (script_index * 6)} a4 n") }.to_h
        script_offset = offset_by_tag.values_at(*PREFERRED_SCRIPTS).find { !_1.nil? } || offset_by_tag.values.first
        return [] unless script_offset

        script = script_list + script_offset
        language_offset = table.unpack1("@#{script} n")
        return [] if language_offset.zero?

        language = script + language_offset
        table.unpack("@#{language + 6} n#{table.unpack1("@#{language + 4} n")}")
      end

      def coverage_glyphs(table, offset)
        coverage_index(table, offset).sort_by(&:last).map(&:first)
      end

      def coverage_index(table, offset)
        format, count = table.unpack("@#{offset} n2")
        values = table.unpack("@#{offset + 4} n#{(format == 1) ? count : count * 3}")
        raise Error, "Malformed font: a coverage table lies outside its table" if values.include?(nil)

        if format == 1
          spend(count)
          values.each_with_index.to_h
        else
          ranges = values.each_slice(3).to_a
          covered = ranges.sum { |first, last, _start_index| [last - first + 1, 0].max }
          raise Error, "Malformed font: a coverage table names #{covered} glyphs" if covered > MAXIMUM_COVERED_GLYPHS

          spend(covered + (ranges.size * GLYPHS_PER_RANGE))

          ranges.each_with_object({}) do |(first, last, start_index), index|
            (first..last).each { |glyph| index[glyph] = start_index + (glyph - first) }
          end
        end
      end

      # Counts glyphs read against the font's budget, raising once it is spent.
      def spend(glyphs)
        @covered_glyphs_left -= glyphs
        raise Error, "Malformed font: its layout tables name more glyphs than their size allows" if @covered_glyphs_left.negative?
      end

      def class_definition(table, offset)
        classes = Hash.new(0)
        format = table.unpack1("@#{offset} n")
        if format == 1
          start, count = table.unpack("@#{offset + 2} n2")
          spend(count)
          table.unpack("@#{offset + 6} n#{count}").each_with_index { |glyph_class, index| classes[start + index] = glyph_class }
        else
          count = table.unpack1("@#{offset + 2} n")
          ranges = table.unpack("@#{offset + 4} n#{count * 3}").each_slice(3).to_a
          spend(ranges.sum { |first, last, _value| [last - first + 1, 0].max } + (ranges.size * GLYPHS_PER_RANGE))
          ranges.each { |first, last, value| (first..last).each { classes[_1] = value } }
        end
        classes
      end

      # Pair subtables may share a coverage or class definition, which their lookups keep: it is held once, by its
      # offset, and charged at each use as reading it again would be.
      def shared(read_by_offset, offset)
        value, cost = read_by_offset[offset]
        if cost
          spend(cost)
        else
          glyphs_left = @covered_glyphs_left
          value = yield(offset)
          read_by_offset[offset] = [value, glyphs_left - @covered_glyphs_left]
        end
        value
      end
    end
  end
end
