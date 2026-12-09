# frozen_string_literal: true

module Gamba
  module Prawn
    module Text
      module Formatted
        # Lays formatted text out line by line inside a box's width and height.
        module Wrap
          def initialize(_array, options)
            @line_wrap = LineWrap.new
            @arranger = Arranger.new(@document, kerning: options[:kerning])
            @disable_wrap_by_char = options[:disable_wrap_by_char]
          end

          def wrap(array)
            initialize_wrap(array)
            loop do
              planned_length, planned_width = planned_line
              @line_wrap.wrap_line(document: @document, kerning: @kerning, width: planned_width || available_width, arranger: @arranger,
                disable_wrap_by_char: @disable_wrap_by_char, hyphenated: !@hyphenation.nil?, planned_length:, counted: @paragraph_justified)
              break unless enough_height_for_this_line?

              move_baseline_down
              print_line
              follow_paragraph_plan if @paragraph_justified
              break if @single_line || @arranger.finished?
            end
            keep_paragraph_plan if @paragraph_justified
            @text = @printed_lines.join("\n")
            @everything_printed = @arranger.finished?
            @arranger.unconsumed
          end

          private

          def print_line
            @nothing_printed = false
            printed_fragments = []
            fragments_this_line = []
            word_spacing = word_spacing_for_this_line
            newline = false
            @arranger.fragments.each do |fragment|
              fragment.word_spacing = word_spacing
              if fragment.text == "\n"
                printed_fragments << "\n" if @printed_lines.last == ""
                newline = true
                break
              end
              printed_fragments << fragment.text
              fragments_this_line << fragment
            end
            @arranger.fragments.replace([])

            accumulated_width = 0
            drawn_fragments = []
            word_break = @document.tagged? && line_ends_between_words?(fragments_this_line.last, newline)
            fragments_this_line.reverse! if @direction == :rtl
            fragments_this_line.last.word_break_after = true if word_break
            fragments_this_line.each do |fragment|
              fragment.default_direction = @direction
              drawn_fragment = [fragment, accumulated_width, @line_wrap.width, word_spacing]
              format_and_draw_fragment(*drawn_fragment)
              drawn_fragments << drawn_fragment if @laid_out_lines
              accumulated_width += fragment.width
            end
            @laid_out_lines << [@baseline_y, drawn_fragments, @descender, @line_wrap.wrapped_width] if @laid_out_lines
            @printed_lines << printed_fragments.map { _1.dup.force_encoding(::Encoding::UTF_8) }.join
          end

          # How many characters the next line of a paragraph justified as a whole takes, and the width to wrap it at,
          # wider than the box when its spaces shrink; nil for as many as fit. A paragraph is planned where its first
          # line starts, or where a line ended other than as planned.
          def planned_line
            return unless @paragraph_justified

            unless @planned_lines
              paragraph = unconsumed_paragraph
              kept_key, kept_lines = @document.send(:kept_paragraph_plan)
              @planned_lines = (kept_lines.dup if kept_key && kept_key == paragraph_plan_key(paragraph)) ||
                Paragraph.lines(document: @document, arranger: @arranger, fragments: paragraph, width: available_width, kerning: @kerning, hyphenated: !@hyphenation.nil?) || []
              @paragraph_consumed = 0
              @paragraph_length = visible_length(paragraph)
            end
            line_end, width = @planned_lines.first
            [line_end - @paragraph_consumed, width] if line_end
          end

          def follow_paragraph_plan
            @paragraph_consumed += @line_wrap.consumed_length
            planned_end, _width = @planned_lines.shift
            # A line ends past its planned end by the white space it keeps at its end, or before it when it did not fit.
            @planned_lines = @paragraph_consumed = nil if @line_wrap.paragraph_finished? || (planned_end && @paragraph_consumed < planned_end)
          end

          # A paragraph the box ran out of room for goes on in the next box, on the next page: that box takes the rest of
          # the plan when it is given the rest of the paragraph, rather than measure it all again on every page. The
          # rest starts past the printed lines by the white space the line that did not fit dropped at its start.
          def keep_paragraph_plan
            # An empty plan is kept too: a paragraph wrapped line by line goes on so, and a last line needs none.
            return if @planned_lines.nil? || @arranger.finished?

            paragraph = unconsumed_paragraph
            rest_start = @paragraph_length - visible_length(paragraph)
            lines = @planned_lines.map { |line_end, width| [line_end - rest_start, width] }
            @document.send(:kept_paragraph_plan=, [paragraph_plan_key(paragraph), lines])
          end

          def unconsumed_paragraph
            @arranger.unconsumed.take_while { _1[:text] != "\n" }
          end

          def visible_length(fragments)
            fragments.sum { LineWrap.visible_length(_1[:text]) }
          end

          # The formats a fragment's width depends on. Colors, links and callbacks do not: a dry run drops colors.
          MEASURED_FORMATS = %i[font size styles character_spacing direction exclude_trailing_white_space].freeze

          # What the widths of a paragraph's words depend on: its fragments' text, compared without soft hyphens since
          # the next box hyphenates again the line this one gave back whole, and their measured formats.
          def paragraph_plan_key(paragraph)
            fragments = paragraph.map do |fragment|
              soft_hyphen = LineWrap::BREAKS_BY_ENCODING[fragment[:text].encoding].soft_hyphen
              fragment.slice(*MEASURED_FORMATS).merge(text: soft_hyphen ? fragment[:text].delete(soft_hyphen) : fragment[:text])
            end
            [available_width, @kerning, @hyphenation, @document.font, @document.font_size, @document.character_spacing, fragments]
          end

          NEXT_LINE_AFTER_A_WORD_BREAK = /\A[ \t\n]/

          # A line breaks between two words on a newline or on the white space wrapping dropped, its own or the
          # next line's; not within a word, at a hyphen or a long word's character, nor when the text ends.
          def line_ends_between_words?(last_fragment, newline)
            return false if last_fragment.nil? || last_fragment.trailing_white_space_drawn? || @arranger.finished?

            newline || last_fragment.trailing_white_space? || @arranger.preview_next_string.match?(NEXT_LINE_AFTER_A_WORD_BREAK)
          end

          def word_spacing_for_this_line
            return 0 unless @align == :justify && @line_wrap.space_count.positive? && !@line_wrap.paragraph_finished?

            (available_width - @line_wrap.width) / @line_wrap.space_count
          end

          # Slack in points, so floating point sums do not drop a line that fits exactly.
          HEIGHT_TOLERANCE = 0.0001

          def enough_height_for_this_line?
            @line_height = @arranger.max_line_height
            @descender = @arranger.max_descender
            @ascender = @arranger.max_ascender
            line_extent = @baseline_y.zero? ? @ascender + @descender : @descender + @line_height + @leading
            return true if @baseline_y.abs + line_extent <= @height + HEIGHT_TOLERANCE

            @arranger.repack_unretrieved(keep_breaks: @paragraph_justified)
            false
          end

          def initialize_wrap(array)
            @text = nil
            @arranger.format_array = array
            @line_height = 0
            @descender = 0
            @ascender = 0
            @baseline_y = 0
            @printed_lines = []
            @laid_out_lines&.clear
            @nothing_printed = true
            @everything_printed = false
            @planned_lines = @paragraph_consumed = @paragraph_length = nil
          end

          def format_and_draw_fragment(fragment, accumulated_width, line_width, word_spacing)
            @arranger.apply_color_and_font_settings(fragment) do
              draw_fragment(fragment, accumulated_width, line_width, word_spacing)
            end
          end
        end
      end
    end
  end
end
