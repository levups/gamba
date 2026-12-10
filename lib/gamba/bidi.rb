# frozen_string_literal: true

module Gamba
  # The Unicode Bidirectional Algorithm (UAX #9, https://www.unicode.org/reports/tr9/) up to rule L2, plus the
  # mirrored glyphs of rule L4, over the Unicode data in data/unicode/bidi.txt, read on first use.
  module Bidi
    DATA_FILE = File.join(Prawn::DATADIR, "unicode", "bidi.txt")
    # BD2's max_depth, and BD16's bracket stack.
    MAX_DEPTH = 125
    MAX_BRACKET_PAIRS = 63
    CLASSES = %i[L R AL EN ES ET AN CS NSM BN B S WS ON LRE LRO RLE RLO PDF LRI RLI FSI PDI].freeze
    REMOVED_BY_X9 = %i[RLE LRE RLO LRO PDF BN].freeze
    OVERRIDE_BY_CLASS = {RLO: :R, LRO: :L}.freeze
    ISOLATE_INITIATORS = %i[LRI RLI FSI].freeze
    NEUTRAL_OR_ISOLATE = %i[B S WS ON LRI RLI FSI PDI].freeze
    # Rule L1 brings these back to the paragraph's level before a segment or paragraph separator and at the end of a
    # line, with the characters X9 removed.
    TRAILING = (%i[WS PDI] + ISOLATE_INITIATORS + REMOVED_BY_X9).freeze
    # BD16 matches a bracket to its canonical equivalent: U+2329 and U+232A decompose to U+3008 and U+3009.
    CANONICAL_BRACKET = {0x2329 => 0x3008, 0x232A => 0x3009}.freeze
    LOAD_LOCK = Mutex.new
    # The explicit directional formatting characters and marks (LRE, RLE, PDF, LRO, RLO, LRI, RLI, FSI, PDI, LRM,
    # RLM and ALM): they steer the algorithm, and are never drawn.
    FORMATTING_CHARACTERS = /[\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]/
    # White space at the start or end of a line, with the formatting characters among it, which stay.
    LEADING_WHITE_SPACE = /\A[\0\t-\r \u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]+/
    TRAILING_WHITE_SPACE = /[\0\t-\r \u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]+\z/
    WHITE_SPACE = "\0\t-\r "

    class << self
      def bidi_class(code_point)
        load_data
        return CLASSES[@bmp_classes.getbyte(code_point)] if code_point < 0x10000

        index = @astral_starts.bsearch_index { _1 > code_point } || @astral_starts.size
        (index.positive? && code_point <= @astral_ends[index - 1]) ? @astral_classes[index - 1] : :L
      end

      # The string without its directional formatting characters, the same string when it has none.
      def without_formatting_characters(string)
        (string.encoding == ::Encoding::UTF_8 && string.match?(FORMATTING_CHARACTERS)) ? string.gsub(FORMATTING_CHARACTERS, "") : string
      end

      # String#lstrip! and #rstrip as they would strip the string without its formatting characters, which stay:
      # the white space a line breaks on goes, even past a mark.
      def lstrip!(string)
        return string.lstrip! unless string.encoding == ::Encoding::UTF_8

        string.sub!(LEADING_WHITE_SPACE) { _1.delete(WHITE_SPACE) }
      end

      def rstrip(string)
        return string.rstrip unless string.encoding == ::Encoding::UTF_8

        string.sub(TRAILING_WHITE_SPACE) { _1.delete(WHITE_SPACE) }
      end

      # The text in UTF-8, nil when it has no such reading.
      def utf8(text)
        text = text.encode(::Encoding::UTF_8) unless text.encoding == ::Encoding::UTF_8
        text if text.valid_encoding?
      rescue EncodingError
        nil
      end

      # Whether a string holds anything that could draw it other than in the order it is written, in a paragraph
      # written from left to right: a right-to-left letter, an Arabic digit, or an embedding or isolate that may
      # start a right-to-left run.
      def reorders?(string)
        load_data
        @reordering.match?(string)
      end

      # 1 for a paragraph whose first strong letter, outside isolates, is written from right to left (rules P2
      # and P3), 0 for one whose first is written from left to right, nil when it has none.
      def paragraph_level(string)
        classes = string.each_codepoint.map { bidi_class(_1) }
        first_strong_level(classes, 0, classes.size, matching_isolates(classes).first)
      end

      # The resolved embedding level of each character of a line, nil for those X9 removes (embeddings, overrides,
      # PDF and boundary neutrals), in a paragraph of the given level, or detected when it is nil.
      def levels(classes, paragraph_level = nil, code_points: nil)
        Paragraph.new(classes, paragraph_level, code_points).levels
      end

      # The level of each character of a line of text: those X9 removes take the level of the one before them, for
      # a renderer to keep them in place.
      def text_levels(string, paragraph_level)
        code_points = string.codepoints
        levels = levels(code_points.map { bidi_class(_1) }, paragraph_level, code_points:)
        previous = paragraph_level
        levels.map! { |level| previous = level || previous }
      end

      # Rule L1: white space and isolate formatting characters back to the paragraph's level at the end of a line
      # and before a segment or paragraph separator. Those X9 removed keep their nil level.
      def reset_trailing_levels(levels, classes, paragraph_level)
        trailing = true
        (classes.size - 1).downto(0) do |index|
          bidi_class = classes[index]
          if bidi_class == :S || bidi_class == :B
            levels[index] = paragraph_level
            trailing = true
          elsif trailing && TRAILING.include?(bidi_class)
            levels[index] = paragraph_level if levels[index]
          else
            trailing = false
          end
        end
        levels
      end

      # Rule L2: the indices of the leveled items from left to right, without those whose level is nil.
      def visual_order(levels)
        order = levels.each_index.reject { levels[_1].nil? }
        return order if order.empty?

        item_levels = order.map { levels[_1] }
        highest = item_levels.max
        lowest_odd = item_levels.min | 1
        highest.downto(lowest_odd) do |level|
          start = 0
          while start < order.size
            if item_levels[start] < level
              start += 1
              next
            end
            stop = start
            stop += 1 while stop < order.size && item_levels[stop] >= level
            order[start...stop] = order[start...stop].reverse
            item_levels[start...stop] = item_levels[start...stop].reverse
            start = stop
          end
        end
        order
      end

      # Rule L4: a run drawn from right to left draws each character that has a mirror image as that image, when
      # the block, given that image, accepts it.
      def mirror(string)
        load_data
        string.gsub(@mirrored) do |character|
          image = @mirror_by_character[character]
          (!block_given? || yield(image)) ? image : character
        end
      end

      # The paired bracket and :o or :c of a bracket's code point, nil for any other.
      def bracket(code_point)
        load_data
        @bracket_by_code_point[code_point]
      end

      # BD9: the index of each isolate initiator's matching PDI, and of each matched PDI's initiator.
      def matching_isolates(classes)
        pdi_by_initiator = {}
        initiator_by_pdi = {}
        open = []
        classes.each_with_index do |bidi_class, index|
          case bidi_class
          when :LRI, :RLI, :FSI then open << index
          when :PDI
            next if open.empty?

            initiator = open.pop
            pdi_by_initiator[initiator] = index
            initiator_by_pdi[index] = initiator
          when :B then open.clear
          end
        end
        [pdi_by_initiator, initiator_by_pdi]
      end

      # Rules P2 and P3 between two indices, skipping isolates: 0 or 1, nil without a strong letter.
      def first_strong_level(classes, from, to, pdi_by_initiator)
        index = from
        while index < to
          case classes[index]
          when :L then return 0
          when :R, :AL then return 1
          when :B then return
          when :LRI, :RLI, :FSI then index = pdi_by_initiator[index] || to
          end
          index += 1
        end
      end

      private

      def load_data
        return if @bmp_classes

        LOAD_LOCK.synchronize do
          next if @bmp_classes

          bmp_classes = "\0".b * 0x10000
          astral = []
          brackets = {}
          mirrors = {}
          reordering = +""
          section = nil
          File.foreach(DATA_FILE) do |line|
            next if line.start_with?("#")

            fields = line.split
            next section = fields.first if fields.size == 1

            case section
            when "classes"
              first, last, bidi_class = fields[0].hex, fields[1].hex, fields[2].to_sym
              index = CLASSES.index(bidi_class)
              (first..[last, 0xFFFF].min).each { bmp_classes.setbyte(_1, index) } if first < 0x10000
              astral << [[first, 0x10000].max, last, bidi_class] if last >= 0x10000
              reordering << format("\\u{%X}-\\u{%X}", first, last) if %i[R AL AN].include?(bidi_class)
            when "brackets" then brackets[fields[0].hex] = [fields[1].hex, fields[2].to_sym]
            when "mirroring" then mirrors[fields[0].hex.chr(::Encoding::UTF_8)] = fields[1].hex.chr(::Encoding::UTF_8)
            end
          end
          @astral_starts = astral.map(&:first)
          @astral_ends = astral.map { _1[1] }
          @astral_classes = astral.map(&:last)
          @bracket_by_code_point = brackets
          @mirror_by_character = mirrors
          @mirrored = Regexp.union(mirrors.keys)
          # RLE, RLO, RLI and FSI may open a right-to-left run.
          @reordering = Regexp.new("[#{reordering}\\u202B\\u202E\\u2067\\u2068]")
          @bmp_classes = bmp_classes
        end
      end
    end

    # One paragraph's resolution, from its classes to its levels (rules X1 to I2, and L1 for a single line).
    class Paragraph
      attr_reader :paragraph_level

      def initialize(classes, paragraph_level, code_points)
        @classes = classes
        @types = classes.dup
        @code_points = code_points
        @pdi_by_initiator, @initiator_by_pdi = Bidi.matching_isolates(classes)
        @paragraph_level = paragraph_level || Bidi.first_strong_level(classes, 0, classes.size, @pdi_by_initiator) || 0
        @levels = Array.new(classes.size, @paragraph_level)
      end

      # Rule L1 applies line by line: a paragraph broken in several lines resolves without it (single_line: false).
      def levels(single_line: true)
        resolve_explicit_levels
        @removed = @classes.map { REMOVED_BY_X9.include?(_1) }
        isolating_run_sequences.each { resolve_sequence(_1) }
        levels = @levels.zip(@removed).map! { |level, removed| level unless removed }
        single_line ? Bidi.reset_trailing_levels(levels, @classes, @paragraph_level) : levels
      end

      private

      # Rules X1 to X8: each character's embedding level, and the override that replaces its class.
      def resolve_explicit_levels
        stack = [[@paragraph_level, nil, false]]
        overflow_isolates = overflow_embeddings = valid_isolates = 0
        @classes.each_with_index do |bidi_class, index|
          level, override, = stack.last
          case bidi_class
          when :RLE, :LRE, :RLO, :LRO
            @levels[index] = level
            new_level = next_level(level, bidi_class == :RLE || bidi_class == :RLO)
            if new_level <= MAX_DEPTH && overflow_isolates.zero? && overflow_embeddings.zero?
              stack << [new_level, OVERRIDE_BY_CLASS[bidi_class], false]
            elsif overflow_isolates.zero?
              overflow_embeddings += 1
            end
          when :RLI, :LRI, :FSI
            @levels[index] = level
            @types[index] = override if override
            right_to_left = bidi_class == :RLI ||
              (bidi_class == :FSI && Bidi.first_strong_level(@classes, index + 1, @pdi_by_initiator[index] || @classes.size, @pdi_by_initiator) == 1)
            new_level = next_level(level, right_to_left)
            if new_level <= MAX_DEPTH && overflow_isolates.zero? && overflow_embeddings.zero?
              valid_isolates += 1
              stack << [new_level, nil, true]
            else
              overflow_isolates += 1
            end
          when :PDI
            if overflow_isolates.positive?
              overflow_isolates -= 1
            elsif valid_isolates.positive?
              overflow_embeddings = 0
              stack.pop until stack.last[2]
              stack.pop
              valid_isolates -= 1
            end
            level, override, = stack.last
            @levels[index] = level
            @types[index] = override if override
          when :PDF
            if overflow_isolates.positive?
              # An embedding opened past an isolate that overflowed closes with it.
            elsif overflow_embeddings.positive?
              overflow_embeddings -= 1
            elsif !stack.last[2] && stack.size >= 2
              stack.pop
            end
            @levels[index] = stack.last[0]
          when :B
            @levels[index] = @paragraph_level
            stack = [[@paragraph_level, nil, false]]
            overflow_isolates = overflow_embeddings = valid_isolates = 0
          when :BN
            @levels[index] = level
          else
            @levels[index] = level
            @types[index] = override if override
          end
        end
      end

      # X2 to X5: the least odd level above for a right-to-left embedding or isolate, the least even one otherwise.
      def next_level(level, right_to_left)
        right_to_left ? (level + 1) | 1 : (level + 2) & ~1
      end

      # BD13 and X10: level runs chained through matching isolate initiators and PDIs, each with its sos and eos.
      def isolating_run_sequences
        kept = @classes.each_index.reject { @removed[_1] }
        runs = kept.chunk_while { |previous, index| @levels[previous] == @levels[index] }
        sequence_by_initiator = {}
        sequences = []
        runs.each do |run|
          initiator = @initiator_by_pdi[run.first] if @classes[run.first] == :PDI
          sequence = initiator && sequence_by_initiator.delete(initiator)
          if sequence
            sequence.concat(run)
          else
            sequence = run
            sequences << sequence
          end
          sequence_by_initiator[run.last] = sequence if ISOLATE_INITIATORS.include?(@classes[run.last]) && @pdi_by_initiator[run.last]
        end
        sequences.map { |indices| [indices, *boundaries(indices)] }
      end

      def boundaries(indices)
        level = @levels[indices.first]
        before = indices.first - 1
        before -= 1 while before >= 0 && @removed[before]
        after = indices.last + 1
        after += 1 while after < @classes.size && @removed[after]
        level_before = (before >= 0) ? @levels[before] : @paragraph_level
        level_after = (after < @classes.size && !ISOLATE_INITIATORS.include?(@classes[indices.last])) ? @levels[after] : @paragraph_level
        [[level, level_before].max.odd? ? :R : :L, [level, level_after].max.odd? ? :R : :L]
      end

      def resolve_sequence((indices, sos, eos))
        types = indices.map { @types[_1] }
        before_weak = types.dup
        resolve_weak_types(types, sos)
        resolve_brackets(indices, types, before_weak, sos) if @code_points
        resolve_neutral_types(indices, types, sos, eos)
        indices.each_with_index do |index, position|
          type = types[position]
          if @levels[index].even?
            @levels[index] += 1 if type == :R
            @levels[index] += 2 if type == :AN || type == :EN
          elsif type == :L || type == :EN || type == :AN
            @levels[index] += 1
          end
        end
      end

      # Rules W1 to W7.
      def resolve_weak_types(types, sos)
        types.each_index do |position|
          next unless types[position] == :NSM

          previous = position.zero? ? sos : types[position - 1]
          types[position] = (ISOLATE_INITIATORS.include?(previous) || previous == :PDI) ? :ON : previous
        end
        strong = sos
        types.each_with_index do |type, position|
          if type == :L || type == :R || type == :AL
            strong = type
          elsif type == :EN && strong == :AL
            types[position] = :AN
          end
        end
        types.map! { (_1 == :AL) ? :R : _1 }
        (1...(types.size - 1)).each do |position|
          before, type, after = types[position - 1], types[position], types[position + 1]
          if type == :ES && before == :EN && after == :EN
            types[position] = :EN
          elsif type == :CS && before == after && (before == :EN || before == :AN)
            types[position] = before
          end
        end
        position = 0
        while position < types.size
          unless types[position] == :ET
            position += 1
            next
          end
          stop = position
          stop += 1 while stop < types.size && types[stop] == :ET
          types.fill(:EN, position...stop) if (position.positive? && types[position - 1] == :EN) || types[stop] == :EN
          position = stop
        end
        types.map! { (_1 == :ES || _1 == :ET || _1 == :CS) ? :ON : _1 }
        strong = sos
        types.each_with_index do |type, position|
          if type == :L || type == :R
            strong = type
          elsif type == :EN && strong == :L
            types[position] = :L
          end
        end
      end

      # Rule N0: a pair of brackets takes the direction of the text it encloses, or of the text before it.
      def resolve_brackets(indices, types, before_weak, sos)
        embedding = @levels[indices.first].odd? ? :R : :L
        bracket_pairs(indices, types).each do |opening, closing|
          inside = ((opening + 1)...closing).map { strong_direction(types[_1]) }
          direction =
            if inside.include?(embedding)
              embedding
            elsif inside.any?
              context = (opening - 1).downto(0).lazy.filter_map { strong_direction(types[_1]) }.first || sos
              (context == embedding) ? embedding : context
            end
          next unless direction

          [opening, closing].each do |position|
            types[position] = direction
            position += 1
            while position < types.size && before_weak[position] == :NSM
              types[position] = direction
              position += 1
            end
          end
        end
      end

      # BD16: the positions of each pair of matching brackets that are still neutral, by opening position.
      def bracket_pairs(indices, types)
        pairs = []
        open = []
        indices.each_with_index do |index, position|
          next unless types[position] == :ON

          paired, kind = Bidi.bracket(@code_points[index])
          next unless paired

          if kind == :o
            break if open.size == MAX_BRACKET_PAIRS

            open << [CANONICAL_BRACKET.fetch(paired, paired), position]
          else
            closer = CANONICAL_BRACKET.fetch(@code_points[index], @code_points[index])
            depth = open.rindex { _1[0] == closer }
            next unless depth

            pairs << [open[depth][1], position]
            open.slice!(depth..)
          end
        end
        pairs.sort!
      end

      # Rules N1 and N2: a run of neutrals between two letters of one direction takes it, others the embedding's.
      def resolve_neutral_types(indices, types, sos, eos)
        embedding = @levels[indices.first].odd? ? :R : :L
        position = 0
        while position < types.size
          unless NEUTRAL_OR_ISOLATE.include?(types[position])
            position += 1
            next
          end
          stop = position
          stop += 1 while stop < types.size && NEUTRAL_OR_ISOLATE.include?(types[stop])
          before = position.zero? ? sos : strong_direction(types[position - 1])
          after = (stop == types.size) ? eos : strong_direction(types[stop])
          types.fill((before == after) ? before : embedding, position...stop)
          position = stop
        end
      end

      # How rules N0 to N2 read a resolved class: numbers count as right-to-left.
      def strong_direction(type)
        case type
        when :L then :L
        when :R, :EN, :AN then :R
        end
      end
    end

    # A paragraph resolved once, as UAX #9 asks before lines are broken, whose lines then take their levels in turn,
    # rule L1 applied to each.
    class ParagraphLines
      SOFT_HYPHEN = 0xAD

      attr_reader :paragraph_level

      def initialize(string, paragraph_level)
        @code_points = string.codepoints
        @classes = @code_points.map { Bidi.bidi_class(_1) }
        paragraph = Paragraph.new(@classes, paragraph_level, @code_points)
        @levels = paragraph.levels(single_line: false)
        @paragraph_level = paragraph.paragraph_level
        @offset = 0
      end

      # The levels of the paragraph's next line, as Bidi.text_levels gives them. A line holds the paragraph's
      # characters in order, less some (the white space a line ends on, zero-width spaces, soft hyphens): nil when
      # one of its characters is not found. A soft hyphen the paragraph does not have there, which hyphenating the
      # rest of it in the next box may add, takes the level before it.
      def next_line_levels(line)
        indices = []
        position = @offset
        line.each_codepoint do |code_point|
          if code_point == SOFT_HYPHEN && @code_points[position] != SOFT_HYPHEN
            indices << nil
            next
          end

          position += 1 while position < @code_points.size && @code_points[position] != code_point
          return nil if position == @code_points.size

          indices << position
          position += 1
        end
        @offset = position
        levels = Bidi.reset_trailing_levels(indices.map { @levels[_1] if _1 }, indices.map { _1 ? @classes[_1] : :BN }, @paragraph_level)
        previous = @paragraph_level
        levels.map! { |level| previous = level || previous }
      end
    end
  end
end
