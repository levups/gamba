# frozen_string_literal: true

module Gamba
  module TrueType
    # Arabic joining without HarfBuzz: each letter's form from its joining type (Unicode chapter 9.2, over
    # data/unicode/joining.txt), then the font's GSUB features for the arab script in HarfBuzz's order: isol, fina,
    # medi and init on the letters of that form, then rlig and liga. Only single (type 1) and ligature (type 4)
    # substitutions: a font needing others for its forms or rlig gets no instance, and draws isolated letters.
    class ArabicShaping
      DATA_FILE = ::File.join(Prawn::DATADIR, "unicode", "joining.txt")
      LOAD_LOCK = Mutex.new
      FORM_FEATURES = %w[isol fina medi init].freeze
      LIGATURE_STAGES = [%w[rlig], %w[liga]].freeze
      # The language system's required feature, applied first to every glyph.
      REQUIRED_FEATURE = "required"
      REQUIRED_FEATURES = [REQUIRED_FEATURE, "isol", "fina", "medi", "init", "rlig"].freeze
      SCRIPT = "arab"
      # The scripts HarfBuzz falls back to, the second a misspelling some fonts have.
      FALLBACK_SCRIPTS = %w[DFLT dflt].freeze
      NONSPACING_MARK = /\A\p{Mn}\z/
      SINGLE_SUBSTITUTION = 1
      LIGATURE_SUBSTITUTION = 4
      EXTENSION_SUBSTITUTION = 7
      # LookupFlag bits and GDEF glyph classes, OpenType specification, "OpenType Layout Common Table Formats".
      IGNORE_BASE_GLYPHS = 0x0002
      IGNORE_LIGATURES = 0x0004
      IGNORE_MARKS = 0x0008
      USE_MARK_FILTERING_SET = 0x0010
      BASE_GLYPH = 1
      LIGATURE_GLYPH = 2
      MARK_GLYPH = 3
      # HarfBuzz's modified combining classes for the harakat: the shadda's 33 sorts before the fathatan's 27, for
      # fonts whose ligatures start with it.
      SHADDA_CLASS = 33
      HARAKAT_CLASSES = 27..32
      # Unicode's longest run of marks HarfBuzz sorts (HB_OT_SHAPE_MAX_COMBINING_MARKS).
      MAX_SORTED_MARKS = 32
      # UAX #53's modifier combining marks, which HarfBuzz moves before the other marks below (220) and above (230).
      MODIFIER_COMBINING_MARKS = [
        0x0654, 0x0655, 0x0658, 0x06DC, 0x06E3, 0x06E7, 0x06E8, 0x08CA, 0x08CB, 0x08CD, 0x08CE, 0x08CF, 0x08D3, 0x08F3
      ].freeze
      BELOW = 220
      ABOVE = 230

      # A GSUB or GDEF table whose offsets point outside it: the font draws isolated letters.
      class MalformedTable < StandardError; end

      Lookup = Struct.new(:type, :flag, :mark_set, :substitutes)

      # How text asks a font to shape it: reversed when it comes in drawing order, a right-to-left run, with the
      # characters around it for the joining of its first and last letters. Overridden text, which an override keeps
      # left to right, comes in reading order and is shaped as HarfBuzz shapes it: reversed grapheme by grapheme.
      Run = Data.define(:reversed, :before, :after, :overridden) do
        def initialize(reversed:, before:, after:, overridden: false)
          super
        end
      end
      LOGICAL = Run.new(reversed: false, before: nil, after: nil)
      # Marks and the zero width joiner stay with the letter before them when HarfBuzz reverses text.
      GRAPHEME_CONTINUATION = /\A[\p{M}\u200D]\z/

      class << self
        # The shaping of a font with arab GSUB features it can apply, nil for any other.
        def for(file)
          shaping = new(file)
          shaping if shaping.usable?
        rescue MalformedTable
          nil
        end

        # The marks, by the combining class HarfBuzz sorts them with.
        def combining_class_by_code_point
          load_data
          @combining_class_by_code_point
        end

        # R, D, C, L or T, nil for a character that does not join (U).
        def joining_type(code_point)
          load_data
          @type_by_code_point[code_point]
        end

        # Whether any character of these joins another.
        def joins?(code_points)
          load_data
          code_points.any? { JOINING.include?(@type_by_code_point[_1]) }
        end

        # Text in reading order as HarfBuzz reverses it to shape it right to left: marks stay after their letter.
        def reverse_graphemes(code_points)
          code_points.slice_before { !_1.chr(::Encoding::UTF_8).match?(GRAPHEME_CONTINUATION) }.reverse_each.flat_map(&:itself)
        end

        # The nearest characters that are not transparent around string[start, length], when they join: a word
        # split across fragments still joins.
        def context(string, start, length)
          load_data
          before = string[0, start].each_codepoint.reverse_each.find { @type_by_code_point[_1] != "T" }
          after = string[(start + length)..].each_codepoint.find { @type_by_code_point[_1] != "T" }
          [before, after].map { |code_point| code_point if JOINING.include?(@type_by_code_point[code_point]) }
        end

        # The feature giving each character its form, nil for those taking none.
        def forms(code_points, before = nil, after = nil)
          load_data
          types = code_points.map { |code_point| joining_side(@type_by_code_point[code_point]) }
          previous = joining_side(before && @type_by_code_point[before])
          following = joining_side(after && @type_by_code_point[after])
          next_types = Array.new(types.size)
          (types.size - 1).downto(0) do |index|
            next_types[index] = following
            following = types[index] unless types[index] == "T"
          end
          forms = Array.new(code_points.size)
          types.each_with_index do |type, index|
            next if type == "T"

            next_type = next_types[index]
            joins_before = DUAL_OR_RIGHT.include?(type) && DUAL_OR_LEFT.include?(previous)
            joins_after = DUAL_OR_LEFT.include?(type) && DUAL_OR_RIGHT.include?(next_type)
            previous = type
            next unless JOINING.include?(type)

            forms[index] = if joins_before && joins_after then "medi"
            elsif joins_before then "fina"
            elsif joins_after then "init"
            else "isol"
            end
          end
          forms
        end

        private

        # A join-causing character (ZWJ, tatweel) joins on both sides like a dual-joining letter, as in HarfBuzz.
        def joining_side(type)
          (type == "C") ? "D" : type
        end

        def load_data
          return if @type_by_code_point

          LOAD_LOCK.synchronize do
            next if @type_by_code_point

            type_by_code_point = {}
            combining_class_by_code_point = {}
            section = nil
            ::File.foreach(DATA_FILE) do |line|
              next if line.start_with?("#")

              fields = line.split
              next section = fields.first if fields.size == 1

              if section == "joining"
                (fields[0].hex..fields[1].hex).each { type_by_code_point[_1] = fields[2].freeze }
              else
                combining_class = modified_combining_class(Integer(fields[2]))
                (fields[0].hex..fields[1].hex).each { combining_class_by_code_point[_1] = combining_class }
              end
            end
            @combining_class_by_code_point = combining_class_by_code_point
            @type_by_code_point = type_by_code_point
          end
        end

        def modified_combining_class(combining_class)
          return HARAKAT_CLASSES.first if combining_class == SHADDA_CLASS

          HARAKAT_CLASSES.cover?(combining_class) ? combining_class + 1 : combining_class
        end
      end

      JOINING = %w[R D C L].freeze
      DUAL_OR_RIGHT = %w[R D].freeze
      DUAL_OR_LEFT = %w[D L].freeze

      def initialize(file)
        @file = file
        @table = file.table("GSUB")
        @glyph_count = file.glyph_count
        @lookups_by_feature = @table ? read_features : {}
        read_glyph_classes(file.table("GDEF")) if usable?
        @ligature_stage_lookups = LIGATURE_STAGES.flat_map { |features| features.flat_map { @lookups_by_feature.fetch(_1, []) }.uniq }
      end

      def usable?
        FORM_FEATURES.any? { @lookups_by_feature.key?(_1) }
      end

      # Glyphs in logical order, the typed characters each stands for, and the characters it was shaped from:
      # [[glyph, code or [code, …], code or [code, …]], …]. The two differ where a haraka was sorted, or left after a
      # ligature of the letters around it.
      def shape(code_points, before: nil, after: nil)
        glyph_by_code = @file.glyph_by_code
        sorted = sort_harakat(code_points)
        forms = self.class.forms(sorted, before, after)
        # [glyph, the characters it was shaped from, form]
        buffer = sorted.each_with_index.map { |code_point, index| [glyph_by_code[code_point], [code_point], forms[index]] }
        synthesize_mark_classes(buffer, sorted) if @synthesized_classes
        @lookups_by_feature.fetch(REQUIRED_FEATURE, []).each { |lookup| apply(buffer, lookup) }
        # Single substitutions change one glyph each: a letter can take its form's lookups one after the other.
        buffer.each do |item|
          @lookups_by_feature[item[2]]&.each { |lookup| substitute(item, lookup) } if item[2]
        end
        glyphs = buffer.to_h { [_1[0], true] }
        @ligature_stage_lookups.each do |lookup|
          next unless lookup.substitutes.each_key.any? { glyphs.key?(_1) }

          apply(buffer, lookup)
          glyphs = buffer.to_h { [_1[0], true] }
        end
        typed_clusters(buffer, code_points)
      end

      private

      # Each glyph takes the next typed characters it stands for, in the order they were typed: copied text gives
      # back what was typed, harakat sorted for the font or left after a ligature included.
      def typed_clusters(buffer, code_points)
        offset = 0
        buffer.map do |glyph, shaped_from|
          count = shaped_from.size
          cluster = (count == 1) ? [glyph, code_points[offset], shaped_from.first] : [glyph, code_points[offset, count], shaped_from]
          offset += count
          cluster
        end
      end

      def apply(buffer, lookup)
        (lookup.type == SINGLE_SUBSTITUTION) ? buffer.each { substitute(_1, lookup) } : ligate(buffer, lookup)
      end

      # Without GDEF glyph classes, a glyph whose character is a nonspacing mark is a mark, as HarfBuzz does.
      def synthesize_mark_classes(buffer, code_points)
        buffer.each_with_index do |item, index|
          @class_by_glyph[item[0]] ||= MARK_GLYPH if code_points[index].chr(::Encoding::UTF_8).match?(NONSPACING_MARK)
        end
      end

      # The harakat of a letter in the order HarfBuzz draws them. Marks of different combining classes commute: the
      # text stays canonically equivalent.
      def sort_harakat(code_points)
        classes = self.class.combining_class_by_code_point
        return code_points unless code_points.each_cons(2).any? { classes.key?(_1) && classes.key?(_2) }

        code_points.slice_when { !(classes.key?(_1) && classes.key?(_2)) }.flat_map do |run|
          next run if run.size == 1 || run.size > MAX_SORTED_MARKS

          move_modifier_marks_first(run.sort_by.with_index { |code_point, index| [classes[code_point], index] }, classes)
        end
      end

      # UAX #53 as HarfBuzz applies it: the modifier marks leading the marks below, then those leading the marks
      # above, move to the front of the sorted marks.
      def move_modifier_marks_first(marks, classes)
        start = 0
        index = 0
        [BELOW, ABOVE].each do |combining_class|
          index += 1 while index < marks.size && classes[marks[index]] < combining_class
          break if index == marks.size
          next if classes[marks[index]] > combining_class

          last = index
          last += 1 while last < marks.size && classes[marks[last]] == combining_class && MODIFIER_COMBINING_MARKS.include?(marks[last])
          next if last == index

          marks[start, last - start] = marks[index...last] + marks[start...index]
          start += last - index
          index = last
        end
        marks
      end

      def substitute(item, lookup)
        glyph = lookup.substitutes[item[0]]
        item[0] = glyph if glyph && !ignored?(item[0], lookup)
      end

      # Each ligature replaces its first component; the marks a lookup skips between components stay after it.
      def ligate(buffer, lookup)
        index = 0
        while index < buffer.size
          item = buffer[index]
          ligatures = lookup.substitutes[item[0]]
          if ligatures && !ignored?(item[0], lookup)
            ligatures.each do |components, ligature|
              positions = component_positions(buffer, index, components, lookup)
              next unless positions

              item[0] = ligature
              item[1] += positions.flat_map { buffer[_1][1] }
              positions.reverse_each { buffer.delete_at(_1) }
              break
            end
          end
          index += 1
        end
      end

      def component_positions(buffer, index, components, lookup)
        position = index
        components.map do |component|
          position += 1
          position += 1 while position < buffer.size && ignored?(buffer[position][0], lookup)
          return nil unless position < buffer.size && buffer[position][0] == component

          position
        end
      end

      def ignored?(glyph, lookup)
        flag = lookup.flag
        case @class_by_glyph[glyph]
        when BASE_GLYPH then flag.anybits?(IGNORE_BASE_GLYPHS)
        when LIGATURE_GLYPH then flag.anybits?(IGNORE_LIGATURES)
        when MARK_GLYPH
          return true if flag.anybits?(IGNORE_MARKS)
          return !lookup.mark_set.key?(glyph) if flag.anybits?(USE_MARK_FILTERING_SET)

          attachment_type = flag >> 8
          attachment_type.nonzero? && @mark_attachment_class_by_glyph[glyph] != attachment_type
        else false
        end
      end

      # The lookups of each feature the arab script's default language uses, in lookup order, parsed.
      def read_features
        script_list, feature_list, lookup_list = u16s(@table, 4, 3)
        language = default_language(script_list)
        return {} unless language

        feature_count = u16(@table, feature_list)
        indices_by_feature = Hash.new { |hash, tag| hash[tag] = [] }
        feature_indices = u16s(@table, language + 6, u16(@table, language + 4)).map { [_1, nil] }
        feature_indices << [u16(@table, language + 2), REQUIRED_FEATURE]
        feature_indices.each do |feature_index, required_tag|
          next if feature_index >= feature_count

          record = feature_list + 2 + (feature_index * 6)
          tag = required_tag || read(@table, record, 4, "a4")
          feature = feature_list + u16(@table, record + 4)
          indices_by_feature[tag].concat(u16s(@table, feature + 4, u16(@table, feature + 2)))
        end
        lookup_count = u16(@table, lookup_list)
        [REQUIRED_FEATURE, *FORM_FEATURES, *LIGATURE_STAGES.flatten].each_with_object({}) do |tag, lookups_by_feature|
          indices = indices_by_feature[tag].select { _1 < lookup_count }
          indices.uniq!
          indices.sort!
          next if indices.empty?

          lookups = indices.map { read_lookup(lookup_list + u16(@table, lookup_list + 2 + (_1 * 2))) }
          if lookups.any?(&:nil?)
            # A form or rlig we cannot apply would draw some letters joined and others not: none is better.
            return {} if REQUIRED_FEATURES.include?(tag)

            lookups.compact!
          end
          lookups_by_feature[tag] = lookups
        end
      end

      # The arab script's default language system, or else DFLT's, as HarfBuzz picks them.
      def default_language(script_list)
        offset_by_tag = Array.new(u16(@table, script_list)) do |index|
          record = script_list + 2 + (index * 6)
          [read(@table, record, 4, "a4"), u16(@table, record + 4)]
        end.to_h
        script_offset = offset_by_tag[[SCRIPT, *FALLBACK_SCRIPTS].find { offset_by_tag.key?(_1) }]
        return unless script_offset

        script = script_list + script_offset
        language = u16(@table, script)
        language.zero? ? nil : script + language
      end

      # A lookup of single or ligature substitutions, nil for any other type.
      def read_lookup(lookup)
        type, flag, subtable_count = u16s(@table, lookup, 3)
        offsets = u16s(@table, lookup + 6, subtable_count)
        mark_set = flag.anybits?(USE_MARK_FILTERING_SET) ? u16(@table, lookup + 6 + (subtable_count * 2)) : nil
        subtables = offsets.map do |offset|
          subtable = lookup + offset
          next [type, subtable] unless type == EXTENSION_SUBSTITUTION

          [u16(@table, subtable + 2), subtable + read(@table, subtable + 4, 4, "N")]
        end
        type = subtables.first&.first || type
        return unless [SINGLE_SUBSTITUTION, LIGATURE_SUBSTITUTION].include?(type) && subtables.all? { _1.first == type }

        substitutes = {}
        subtables.each do |_type, subtable|
          (type == SINGLE_SUBSTITUTION) ? read_single(subtable, substitutes) : read_ligatures(subtable, substitutes)
        end
        Lookup.new(type, flag, mark_set, substitutes)
      end

      # A glyph covered by two subtables takes the first one's substitute.
      def read_single(subtable, substitutes)
        format, coverage_offset = u16s(@table, subtable, 2)
        coverage = coverage_glyphs(subtable + coverage_offset)
        case format
        when 1
          delta = read(@table, subtable + 4, 2, "s>")
          coverage.each { |glyph| substitutes[glyph] ||= (glyph + delta) % 0x10000 }
        when 2
          outputs = u16s(@table, subtable + 6, u16(@table, subtable + 4))
          coverage.each_with_index { |glyph, index| substitutes[glyph] ||= outputs[index] if outputs[index] }
        else raise MalformedTable
        end
        substitutes.delete_if { |_glyph, output| output >= @glyph_count }
      end

      def read_ligatures(subtable, ligatures_by_glyph)
        raise MalformedTable unless u16(@table, subtable) == 1

        coverage = coverage_glyphs(subtable + u16(@table, subtable + 2))
        u16s(@table, subtable + 6, u16(@table, subtable + 4)).each_with_index do |set_offset, index|
          glyph = coverage[index] or break
          set = subtable + set_offset
          u16s(@table, set + 2, u16(@table, set)).each do |ligature_offset|
            ligature = set + ligature_offset
            ligature_glyph, component_count = u16s(@table, ligature, 2)
            next if ligature_glyph >= @glyph_count || component_count < 2

            (ligatures_by_glyph[glyph] ||= []) << [u16s(@table, ligature + 4, component_count - 1), ligature_glyph]
          end
        end
      end

      def read_glyph_classes(gdef)
        @class_by_glyph = {}
        @mark_attachment_class_by_glyph = {}
        @synthesized_classes = true
        sets = []
        if gdef
          version = read(gdef, 0, 4, "N")
          class_offset = u16(gdef, 4)
          attachment_offset = u16(gdef, 10)
          @synthesized_classes = class_offset.zero?
          @class_by_glyph = class_definition(gdef, class_offset) unless class_offset.zero?
          @mark_attachment_class_by_glyph = class_definition(gdef, attachment_offset) unless attachment_offset.zero?
          mark_sets_offset = (version >= 0x00010002) ? u16(gdef, 12) : 0
          sets = mark_sets_offset.zero? ? [] : Array.new(u16(gdef, mark_sets_offset + 2)) { mark_sets_offset + read(gdef, mark_sets_offset + 4 + (_1 * 4), 4, "N") }
        end
        @lookups_by_feature.each_value do |lookups|
          lookups.each do |lookup|
            next unless lookup.mark_set

            offset = sets[lookup.mark_set]
            lookup.mark_set = offset ? coverage_glyphs(offset, gdef).to_h { [_1, true] } : {}
          end
        end
      end

      # Glyphs in coverage index order, those past the font's last glyph dropped.
      def coverage_glyphs(offset, table = @table)
        format, count = u16s(table, offset, 2)
        case format
        when 1 then u16s(table, offset + 4, count)
        when 2
          u16s(table, offset + 4, count * 3).each_slice(3).flat_map do |first, last, _start_index|
            (first..[last, @glyph_count - 1].min).to_a
          end
        else raise MalformedTable
        end
      end

      def class_definition(table, offset)
        classes = {}
        case u16(table, offset)
        when 1
          start, count = u16s(table, offset + 2, 2)
          u16s(table, offset + 6, count).each_with_index { |glyph_class, index| classes[start + index] = glyph_class }
        when 2
          u16s(table, offset + 4, u16(table, offset + 2) * 3).each_slice(3) do |first, last, glyph_class|
            (first..[last, @glyph_count - 1].min).each { classes[_1] = glyph_class }
          end
        else raise MalformedTable
        end
        classes
      end

      def u16(table, offset)
        read(table, offset, 2, "n")
      end

      def u16s(table, offset, count)
        return [] if count.zero?

        read(table, offset, count * 2, "n#{count}", all: true)
      end

      def read(table, offset, size, directive, all: false)
        raise MalformedTable unless offset >= 0 && offset + size <= table.bytesize

        all ? table.unpack("@#{offset} #{directive}") : table.unpack1("@#{offset} #{directive}")
      end
    end
  end
end
