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
              @line_wrap.wrap_line(document: @document, kerning: @kerning, width: available_width, arranger: @arranger,
                disable_wrap_by_char: @disable_wrap_by_char, hyphenated: !@hyphenation.nil?, direction: @direction, line_text: false)
              break unless enough_height_for_this_line?

              move_baseline_down
              print_line
              break if @single_line || @arranger.finished?
            end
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
            @arranger.fragments.clear

            accumulated_width = 0
            drawn_fragments = [] if @laid_out_lines
            word_break = @document.tagged? && line_ends_between_words?(fragments_this_line.last, newline)
            fragments_this_line.reverse! if @direction == :rtl
            fragments_this_line.last.word_break_after = true if word_break
            line_width = @line_wrap.width
            fragments_this_line.each do |fragment|
              fragment.default_direction = @direction
              format_and_draw_fragment(fragment, accumulated_width, line_width, word_spacing)
              drawn_fragments << [fragment, accumulated_width, line_width, word_spacing] if drawn_fragments
              accumulated_width += fragment.width
            end
            @laid_out_lines << [@baseline_y, drawn_fragments, @descender, @line_wrap.wrapped_width] if @laid_out_lines
            @printed_lines << printed_fragments.map { (_1.encoding == ::Encoding::UTF_8) ? _1 : _1.dup.force_encoding(::Encoding::UTF_8) }.join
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

            @arranger.repack_unretrieved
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
