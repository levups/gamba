# frozen_string_literal: true

require "strscan"

module Gamba
  module Prawn
    module Text
      module Formatted
        # Fills one line with as many words of the arranger's fragments as fit, breaking after spaces, hyphens and
        # soft hyphens, and inside a word only when the line holds a single one.
        class LineWrap
          # Characters and patterns of one encoding, computed once: Prawn rebuilt them for every line.
          Breaks = Data.define(:soft_hyphen, :zero_width_space, :scan_pattern, :word_division_pattern, :ends_with_break_pattern,
            :last_word_pattern, :begins_with_break_pattern, :white_space_pattern)

          # Far below what any reader can see, far above floating point rounding.
          SPACED_WIDTH_TOLERANCE_POINTS = 0.000001

          BREAKS_BY_ENCODING = Hash.new do |cache, encoding|
            cache[encoding] = breaks_for(encoding)
          end

          def self.encode_or_nil(character, encoding)
            character.encode(encoding)
          rescue ::Encoding::InvalidByteSequenceError, ::Encoding::UndefinedConversionError
            nil
          end

          def self.breaks_for(encoding)
            soft_hyphen = encode_or_nil(SHY, encoding)
            zero_width_space = encode_or_nil(ZWSP, encoding)
            whitespace = " \t#{zero_width_space}".encode(encoding)
            break_characters = [whitespace, soft_hyphen, "-"].join
            patterns = ["[^#{break_characters}]+#{soft_hyphen}", "[^#{break_characters}]+-+", "[^#{break_characters}]+", "[#{whitespace}]+",
              "-+[^#{break_characters}]*", soft_hyphen.to_s]
            Breaks.new(
              soft_hyphen: soft_hyphen&.freeze,
              zero_width_space: zero_width_space&.freeze,
              scan_pattern: Regexp.new(patterns.map { _1.encode(encoding) }.join("|")),
              word_division_pattern: Regexp.union([*["\t", "\n", "\v", "\r", " "].map { _1.encode(encoding) }, zero_width_space, soft_hyphen, "-"].compact),
              ends_with_break_pattern: Regexp.new("[#{break_characters}]$"),
              last_word_pattern: Regexp.new("[^#{break_characters}]*$"),
              begins_with_break_pattern: Regexp.new("^[#{break_characters}]"),
              white_space_pattern: Regexp.new("\\A[#{whitespace}]+\\z")
            )
          end

          # The width the line was wrapped at: its words' widths summed one by one, which floating point rounding
          # and kerning between words set apart from the width of the whole line.
          attr_reader :space_count, :wrapped_width

          # How many characters of its paragraph the line took, the white space it dropped at its start included, its
          # soft hyphens not: a box hyphenates again the words of a line it could not hold, which it gave back whole.
          # Counted only for a paragraph broken as a whole (counted: true), or measured for one.
          attr_reader :consumed_length

          def self.visible_length(text)
            soft_hyphen = BREAKS_BY_ENCODING[text.encoding].soft_hyphen
            soft_hyphen ? text.length - text.count(soft_hyphen) : text.length
          end

          def width
            @accumulated_width || 0
          end

          def paragraph_finished?
            @newline_encountered || next_string_newline? || @arranger.finished?
          end

          def tokenize(fragment)
            fragment.scan(BREAKS_BY_ENCODING[fragment.encoding].scan_pattern)
          end

          def wrap_line(options)
            initialize_line(options)
            while (fragment = @arranger.next_string)
              @fragment_output = +""
              if first_fragment_on_this_line?(fragment)
                # lstrip! drops only one-byte characters: bytes count them without scanning the text.
                bytesize = fragment.bytesize
                fragment.lstrip!
                @consumed_length += bytesize - fragment.bytesize
                drop_leading_soft_hyphens(fragment) if @hyphenated
              end
              next if empty_line?(fragment)
              break unless apply_font_settings_and_add_fragment_to_line(fragment)
            end
            return if @segments

            @arranger.finalize_line
            @wrapped_width = @accumulated_width
            @accumulated_width = @arranger.line_width
            @space_count = @arranger.space_count
            @arranger.line
          end

          private

          def first_fragment_on_this_line?(fragment)
            line_empty? && fragment != "\n"
          end

          def empty_line?(fragment)
            empty = line_empty? && fragment.empty? && next_string_newline?
            @arranger.update_last_string("", "", BREAKS_BY_ENCODING[fragment.encoding].soft_hyphen) if empty
            empty
          end

          def next_string_newline?
            @arranger.preview_next_string == "\n"
          end

          def apply_font_settings_and_add_fragment_to_line(fragment)
            added = nil
            @arranger.apply_font_settings { added = add_fragment_to_line(fragment) }
            added
          end

          def add_fragment_to_line(fragment)
            case fragment
            when "" then return true
            when "\n"
              @newline_encountered = true
              return false
            end

            breaks = BREAKS_BY_ENCODING[fragment.encoding]
            # A paragraph measured whole meets the same words and spaces again and again, in this fragment's font.
            @width_by_string = {} if @segments
            character_spacing = counted_character_spacing
            # Character spacing follows every glyph, the last one of a word too, but a word measured alone counts it
            # only between its own glyphs: the spacing after the last glyph goes before the next word. Not before the
            # next fragment, drawn where the widths of those before it end, without that spacing.
            @spacing_after_line = 0
            # Measured word by word, spaced text sums to a hair more than its own width_of: a line that wide still fits,
            # unspaced fragments after it too.
            @fit_width = @width + SPACED_WIDTH_TOLERANCE_POINTS unless character_spacing.zero?
            zero_width_space = breaks.zero_width_space
            # A zero-width space is never drawn, so no spacing follows it: white space holding one is measured without it.
            without_zero_width_spaces = zero_width_space && !character_spacing.zero?
            if @hyphenated
              @word_start_width = @accumulated_width
              @word_prefix = +""
            end
            # Words are read one at a time: a line stops long before the end of its paragraph.
            scanner = StringScanner.new(fragment)
            while (segment = scanner.scan(breaks.scan_pattern))
              # The spacing measured before the segment, which it leaves behind when it starts a line.
              if @segments
                leading_spacing = if !@hyphenated
                  @spacing_after_line
                elsif @word_prefix.empty?
                  @word_start_width - @accumulated_width
                else
                  character_spacing
                end
              end
              if @planned_length && past_planned_break?(segment, breaks)
                fits = false
              elsif @hyphenated
                fits = syllable_fits?(segment, breaks, character_spacing, without_zero_width_spaces)
              else
                measured = (without_zero_width_spaces && segment.include?(zero_width_space)) ? segment.delete(zero_width_space) : segment
                if segment == zero_width_space || measured.empty?
                  fits = @accumulated_width <= @fit_width
                  @segment_end_width = @accumulated_width if @segments
                else
                  measured_width = @width_by_string ? width_of(measured) : @document.width_of(measured, @width_options)
                  segment_width = measured_width + @spacing_after_line
                  segment_end_width = @accumulated_width + segment_width
                  @segment_end_width = segment_end_width if @segments
                  # Measuring a paragraph, a word wider than a line stops it: it would start its own line, after no spacing.
                  if (fits = segment_end_width <= @fit_width && !(@word_width_limit && measured_width > @word_width_limit))
                    @accumulated_width += segment_width
                    if breaks.soft_hyphen && segment.end_with?(breaks.soft_hyphen)
                      # A soft hyphen is dropped within a line, and the spacing after it; alone, it adds nothing.
                      lone_soft_hyphen = segment == breaks.soft_hyphen
                      @accumulated_width -= @document.width_of(breaks.soft_hyphen, @width_options) + (lone_soft_hyphen ? @spacing_after_line : character_spacing)
                      @spacing_after_line = character_spacing unless lone_soft_hyphen
                    else
                      @spacing_after_line = character_spacing
                    end
                  end
                end
              end
              if fits
                @fragment_output << segment
                if @counted
                  @consumed_length += visible_segment_length(segment, breaks)
                  @segments&.push([segment, @consumed_length, @segment_end_width, @accumulated_width, !character_spacing.zero?, leading_spacing])
                end
              else
                @line_contains_more_than_one_word = false if @accumulated_width.zero? && @line_contains_more_than_one_word
                end_of_the_line_reached(segment)
                fragment_finished(fragment)
                return false
              end
            end
            fragment_finished(fragment)
            true
          end

          # Text a box hyphenates: kerning joins the syllables a soft hyphen ends, so each is measured with those of
          # its word before it, and with its hyphen for the line to end there. Measured alone, they let lines overflow.
          def syllable_fits?(segment, breaks, character_spacing, without_zero_width_spaces)
            zero_width_space = breaks.zero_width_space
            word = @word_prefix + segment
            measured = (without_zero_width_spaces && word.include?(zero_width_space)) ? word.delete(zero_width_space) : word
            if segment == zero_width_space || measured.empty?
              @segment_end_width = @accumulated_width
              return @accumulated_width <= @fit_width
            end

            word_width = width_of(measured)
            if @word_width_limit && word_width > @word_width_limit
              # Measuring a paragraph: a word wider than a line breaks at one of its soft hyphens all the same, so it
              # is measured again from the last one, which also keeps the words measured no longer than a line.
              return false if @word_prefix.empty?

              @word_start_width = @accumulated_width + character_spacing
              @word_prefix = +""
              word = segment
              measured = (without_zero_width_spaces && word.include?(zero_width_space)) ? word.delete(zero_width_space) : word
              word_width = width_of(measured)
              return false if word_width > @word_width_limit
            end
            @segment_end_width = @word_start_width + word_width
            return false unless @segment_end_width <= @fit_width

            soft_hyphen = breaks.soft_hyphen
            if soft_hyphen && segment.end_with?(soft_hyphen)
              @word_prefix = word.delete_suffix(soft_hyphen)
              @accumulated_width = @word_start_width + @document.width_of(@word_prefix, @width_options)
            else
              @accumulated_width = @word_start_width + word_width
              @word_start_width = @accumulated_width + character_spacing
              @word_prefix = +""
            end
            @spacing_after_line = character_spacing
            true
          end

          def width_of(string)
            return @document.width_of(string, @width_options) unless @width_by_string

            @width_by_string[string] ||= @document.width_of(string, @width_options)
          end

          # A line of a paragraph broken as a whole ends where it was planned to: no word starts past that many
          # characters, though the white space after it may still trail.
          def past_planned_break?(segment, breaks)
            @consumed_length + visible_segment_length(segment, breaks) > @planned_length && !segment.match?(breaks.white_space_pattern)
          end

          # A soft hyphen only ever ends a segment.
          def visible_segment_length(segment, breaks)
            (breaks.soft_hyphen && segment.end_with?(breaks.soft_hyphen)) ? segment.length - 1 : segment.length
          end

          def line_empty?
            @line_empty && @accumulated_width.zero?
          end

          def initialize_line(options)
            @document = options[:document]
            # Shared by every word measured on the line: passing kerning: to each call built a hash per word.
            @width_options = {kerning: options[:kerning]}
            @width = options[:width]
            @disable_wrap_by_char = options[:disable_wrap_by_char]
            @hyphenated = options[:hyphenated]
            @planned_length = options[:planned_length]
            @segments = options[:segments]
            @counted = options[:counted] || !@segments.nil?
            @word_width_limit = options[:word_width_limit]
            @consumed_length = 0
            @accumulated_width = 0
            @fit_width = @width
            @line_empty = true
            @line_contains_more_than_one_word = false
            @arranger = options[:arranger]
            @arranger.initialize_line
            @newline_encountered = false
            @line_full = false
          end

          def fragment_finished(fragment)
            if fragment == "\n"
              @newline_encountered = true
              @line_empty = false
            else
              update_output_based_on_last_fragment(fragment, BREAKS_BY_ENCODING[fragment.encoding].soft_hyphen)
              update_line_status_based_on_last_output
              pull_preceding_fragment_to_join_this_one?(fragment)
            end
            remember_this_fragment_for_backward_looking_ops
          end

          def update_output_based_on_last_fragment(fragment, normalized_soft_hyphen = nil)
            remaining_text = fragment.slice(@fragment_output.length..fragment.length)
            raise Errors::CannotFit if line_finished? && line_empty? && @fragment_output.empty? && !fragment.strip.empty?

            @arranger.update_last_string(@fragment_output, remaining_text, normalized_soft_hyphen)
          end

          def pull_preceding_fragment_to_join_this_one?(current_fragment)
            return unless @fragment_output.empty? && !current_fragment.empty? && @line_contains_more_than_one_word
            return if @previous_fragment_ended_with_breakable || fragment_begins_with_breakable?(current_fragment)

            @fragment_output = @previous_fragment_output_without_last_word
            update_output_based_on_last_fragment(@previous_fragment)
          end

          def remember_this_fragment_for_backward_looking_ops
            @previous_fragment = @fragment_output.dup
            breaks = BREAKS_BY_ENCODING[@previous_fragment.encoding]
            @previous_fragment_ended_with_breakable = @previous_fragment.match?(breaks.ends_with_break_pattern)
            last_word = @previous_fragment.slice(breaks.last_word_pattern)
            @previous_fragment_output_without_last_word = @previous_fragment.slice(0, @previous_fragment.length - (last_word&.length || 0))
          end

          def fragment_begins_with_breakable?(fragment)
            fragment.match?(BREAKS_BY_ENCODING[fragment.encoding].begins_with_break_pattern)
          end

          def line_finished?
            @line_full || paragraph_finished?
          end

          def update_line_status_based_on_last_output
            @line_contains_more_than_one_word = true if @fragment_output&.match?(BREAKS_BY_ENCODING[@fragment_output.encoding].word_division_pattern)
          end

          def end_of_the_line_reached(segment)
            update_line_status_based_on_last_output
            wrap_by_char(segment) unless @disable_wrap_by_char || @line_contains_more_than_one_word
            @line_full = true
          end

          def wrap_by_char(segment)
            return wrap_hyphenated_by_char(segment) if @hyphenated

            character_spacing = counted_character_spacing
            segment.each_char do |character|
              character_width = @document.width_of(character) + @spacing_after_line
              break unless @accumulated_width + character_width <= @fit_width

              @accumulated_width += character_width
              @fragment_output << character
              @spacing_after_line = character_spacing
            end
          end

          # A syllable too wide for its line is broken between letters, whole graphemes at a time. One that fits
          # without the hyphen its break needs would end the line as if the word ended there: its last grapheme moves
          # to the next line too. Only a column narrower than one letter and a hyphen ends a line there unmarked.
          def wrap_hyphenated_by_char(segment)
            soft_hyphen = BREAKS_BY_ENCODING[segment.encoding].soft_hyphen
            letters = (soft_hyphen && segment.end_with?(soft_hyphen)) ? segment.chomp(soft_hyphen) : segment
            character_spacing = counted_character_spacing
            added_widths = []
            letters.each_grapheme_cluster do |grapheme|
              grapheme_width = grapheme.each_char.sum { @document.width_of(_1) + character_spacing } - character_spacing + @spacing_after_line
              break unless @accumulated_width + grapheme_width <= @fit_width

              @accumulated_width += grapheme_width
              @spacing_after_line = character_spacing
              @fragment_output << grapheme
              added_widths << [grapheme.length, grapheme_width]
            end
            return unless letters.length < segment.length && added_widths.sum(&:first) == letters.length && added_widths.size > 1

            length, width = added_widths.last
            @fragment_output.slice!(-length..)
            @accumulated_width -= width
          end

          # The rest of a syllable broken at a column narrower than one letter and a hyphen starts with that hyphen.
          def drop_leading_soft_hyphens(fragment)
            soft_hyphen = BREAKS_BY_ENCODING[fragment.encoding].soft_hyphen
            fragment.slice!(0) while soft_hyphen && fragment.start_with?(soft_hyphen)
          end

          # Negative spacing left uncounted only makes a line break a little early, inside its box, as in Prawn: only
          # positive spacing, which overflows, is counted after each word.
          def counted_character_spacing
            [@document.character_spacing, 0].max
          end
        end
      end
    end
  end
end
