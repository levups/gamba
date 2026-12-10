# frozen_string_literal: true

module Gamba
  module Prawn
    module Text
      module Formatted
        # The line wrapper of a paragraph broken as a whole (justify: :paragraph): it counts the characters each line
        # takes, ends a line where the paragraph's plan says, and measures the whole paragraph for that plan. Its loops
        # repeat LineWrap's with that counting added, so that text wrapped line by line pays nothing for it: a change to
        # LineWrap#wrap_line, #add_fragment_to_line or #syllable_fits? goes here too.
        class PlannedLineWrap < LineWrap
          WHITE_SPACE_PATTERN_BY_ENCODING = Hash.new do |cache, encoding|
            whitespace = " \t#{BREAKS_BY_ENCODING[encoding].zero_width_space}".encode(encoding)
            cache[encoding] = Regexp.new("\\A[#{whitespace}]+\\z")
          end

          # How many characters of its paragraph the line took, the white space it dropped at its start included, its
          # soft hyphens not: a box hyphenates again the words of a line it could not hold, which it gave back whole.
          attr_reader :consumed_length

          def self.visible_length(text)
            soft_hyphen = BREAKS_BY_ENCODING[text.encoding].soft_hyphen
            soft_hyphen ? text.length - text.count(soft_hyphen) : text.length
          end

          def self.white_space?(text)
            text.match?(WHITE_SPACE_PATTERN_BY_ENCODING[text.encoding])
          end

          # segments: measures the rest of the paragraph instead, pushing each word and space it reaches with where it
          # ends, and finalizes no line.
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
            @spacing_after_line = 0
            @fit_width = @width + SPACED_WIDTH_TOLERANCE_POINTS unless character_spacing.zero?
            zero_width_space = breaks.zero_width_space
            without_zero_width_spaces = zero_width_space && !character_spacing.zero?
            if @hyphenated
              @word_start_width = @accumulated_width
              @word_prefix = +""
            end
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
                  @segment_end_width = @accumulated_width
                else
                  measured_width = width_of(measured)
                  segment_width = measured_width + @spacing_after_line
                  @segment_end_width = @accumulated_width + segment_width
                  # Measuring a paragraph, a word wider than a line stops it: it would start its own line, after no spacing.
                  if (fits = @segment_end_width <= @fit_width && !(@word_width_limit && measured_width > @word_width_limit))
                    @accumulated_width += segment_width
                    if breaks.soft_hyphen && segment.end_with?(breaks.soft_hyphen)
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
                @consumed_length += visible_segment_length(segment, breaks)
                @segments&.push([segment, @consumed_length, @segment_end_width, @accumulated_width, !character_spacing.zero?, leading_spacing])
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
            @consumed_length + visible_segment_length(segment, breaks) > @planned_length && !self.class.white_space?(segment)
          end

          # A soft hyphen only ever ends a segment.
          def visible_segment_length(segment, breaks)
            (breaks.soft_hyphen && segment.end_with?(breaks.soft_hyphen)) ? segment.length - 1 : segment.length
          end

          def initialize_line(options)
            super
            @planned_length = options[:planned_length]
            @segments = options[:segments]
            @word_width_limit = options[:word_width_limit]
            @consumed_length = 0
          end
        end
      end
    end
  end
end
