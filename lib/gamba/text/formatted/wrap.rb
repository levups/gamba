# frozen_string_literal: true

module Gamba
  module Prawn
    module Text
      module Formatted
        # Lays formatted text out line by line inside a box's width and height.
        module Wrap
          def initialize(_array, options)
            @line_wrap = LineWrap.new
            @arranger = Arranger.new(@document, kerning: options[:kerning], direction: @direction)
            @disable_wrap_by_char = options[:disable_wrap_by_char]
          end

          def wrap(array)
            initialize_wrap(array)
            loop do
              @line_wrap.wrap_line(document: @document, kerning: @kerning, width: available_width, arranger: @arranger,
                disable_wrap_by_char: @disable_wrap_by_char, hyphenated: !@hyphenation.nil?, shaping: @arranger.shaping,
                bidi: @direction == :auto)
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
            newline = false
            @arranger.fragments.each do |fragment|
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
            @line_width = @line_wrap.width
            if @direction == :auto
              fragments_this_line = bidi_fragments(fragments_this_line, word_break, newline)
              @paragraph_level = nil if newline
            else
              fragments_this_line.reverse! if @direction == :rtl
              fragments_this_line.last.word_break_after = true if word_break
            end
            # From the line's width once its letters are joined, so a justified line spans the box.
            word_spacing = word_spacing_for_this_line
            fragments_this_line.each { _1.word_spacing = word_spacing }
            fragments_this_line.each do |fragment|
              fragment.default_direction = @direction
              drawn_fragment = [fragment, accumulated_width, @line_width, word_spacing]
              format_and_draw_fragment(*drawn_fragment)
              drawn_fragments << drawn_fragment if @laid_out_lines
              accumulated_width += fragment.width
            end
            @laid_out_lines << [@baseline_y, drawn_fragments, @descender, @line_wrap.wrapped_width, @align, @line_direction] if @laid_out_lines
            @printed_lines << printed_fragments.map { _1.dup.force_encoding(::Encoding::UTF_8) }.join
          end

          NEXT_LINE_AFTER_A_WORD_BREAK = /\A[ \t\n]/

          # direction: :auto draws a line in the order of the Unicode Bidirectional Algorithm, in a paragraph whose
          # direction is that of its first letter, aligned on that side unless told otherwise. Each fragment is cut
          # where its level changes, and the pieces run from right to left are drawn reversed, brackets mirrored.
          def bidi_fragments(fragments, word_break, newline)
            fragments.last.word_break_after = true if word_break
            @paragraph_level ||= bidi_paragraph_level(fragments, newline)
            @line_direction = @paragraph_level.odd? ? :rtl : :ltr
            @align = (@line_direction == :rtl) ? :right : :left if @auto_align
            texts = fragments.map(&:bidi_text)
            return fragments unless texts.all? { _1.encoding == ::Encoding::UTF_8 }

            line = texts.join
            return fragments if @paragraph_level.zero? && !Bidi.reorders?(line)

            levels = Bidi.text_levels(line, @paragraph_level)
            # The directional formatting characters set the levels, then leave the line: its fragments draw without.
            visible_line = Bidi.without_formatting_characters(line)
            unless visible_line.equal?(line)
              levels = levels.zip(line.each_char).filter_map { |level, character| level unless Bidi::FORMATTING_CHARACTERS.match?(character) }
              line = visible_line
              texts = fragments.map(&:text)
            end
            pieces = []
            offset = 0
            fragments.each_with_index do |fragment, fragment_index|
              length = texts[fragment_index].length
              levels[offset, length].each_with_index.chunk_while { |(level, _), (next_level, _)| level == next_level }.each do |run|
                pieces << [fragment, offset + run.first[1], run.size, run.first[0]]
              end
              offset += length
            end
            joined_width_by_fragment = {}
            ordered = Bidi.visual_order(pieces.map(&:last)).map do |index|
              fragment, start, length, level = pieces[index]
              overridden = level.even? && Gamba::TrueType::ArabicShaping.joins?(line[start, length].codepoints)
              next fragment if level.even? && length == fragment.text.length && !overridden

              piece = Fragment.new(level.odd? ? mirrored(fragment, line[start, length].reverse) : line[start, length],
                fragment.format_state.except(:exclude_trailing_white_space, :normalized_soft_hyphen, :direction), @document)
              piece.word_break_after = word_break && index == pieces.size - 1
              piece.shaping = (level.odd? || overridden) ? reversed_shaping(line, levels, start, length, overridden) : fragment.shaping
              piece.word_spacing = fragment.word_spacing
              @arranger.measure(piece)
              if Gamba::TrueType::ArabicShaping.joins?(fragment.text.codepoints)
                joined_width_by_fragment[fragment] = joined_width_by_fragment.fetch(fragment, 0) + natural_width(piece)
              end
              piece
            end
            # Wrapping measured each fragment's letters apart from those of its neighbours: the line aligns on the
            # width its joined letters take.
            joined_width_by_fragment.each do |fragment, width|
              @line_width += width - natural_width(fragment)
            end
            ordered
          end

          def natural_width(fragment)
            fragment.width - (fragment.word_spacing * fragment.space_count)
          end

          # A right-to-left piece comes reversed, and its first and last letters join the letters around it at its
          # level, in other fragments too: not across an override or embedding, whose characters have left the line.
          # Arabic an override keeps left to right is shaped as HarfBuzz shapes it: reversed, so the letters around
          # it swap sides.
          def reversed_shaping(line, levels, start, length, overridden)
            level = levels[start]
            first = start
            first -= 1 while first.positive? && levels[first - 1] == level
            last = start + length
            last += 1 while last < levels.size && levels[last] == level
            before, after = Gamba::TrueType::ArabicShaping.context(line[first...last], start - first, length)
            before, after = after, before if overridden
            Gamba::TrueType::ArabicShaping::Run.new(reversed: true, before:, after:, overridden:)
          end

          # Rules P2 and P3 over the paragraph, from this line to its end, read once: isolates may span fragments.
          # A line ending on a newline ends its paragraph: what follows is the next one's.
          def bidi_paragraph_level(fragments, newline)
            texts = fragments.map(&:bidi_text)
            (newline ? [] : @arranger.unconsumed).each do |hash|
              break if hash[:text] == "\n"

              texts << hash[:text]
            end
            Bidi.paragraph_level(texts.select { _1.encoding == ::Encoding::UTF_8 }.join) || 0
          end

          # A line drawn from right to left mirrors only the characters its font has a mirror image for.
          def mirrored(fragment, text)
            mirrored_text = text
            @arranger.apply_font_settings(fragment) { mirrored_text = Bidi.mirror(text) { @document.font.glyph_present?(_1) } }
            mirrored_text
          end

          # A line breaks between two words on a newline or on the white space wrapping dropped, its own or the
          # next line's; not within a word, at a hyphen or a long word's character, nor when the text ends.
          def line_ends_between_words?(last_fragment, newline)
            return false if last_fragment.nil? || last_fragment.trailing_white_space_drawn? || @arranger.finished?

            newline || last_fragment.trailing_white_space? || @arranger.preview_next_string.match?(NEXT_LINE_AFTER_A_WORD_BREAK)
          end

          def word_spacing_for_this_line
            return 0 unless @align == :justify && @line_wrap.space_count.positive? && !@line_wrap.paragraph_finished?

            (available_width - @line_width) / @line_wrap.space_count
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
            @arranger.shaping = (Gamba::TrueType::ArabicShaping::LOGICAL if @direction == :auto)
            @line_height = 0
            @descender = 0
            @ascender = 0
            @baseline_y = 0
            @printed_lines = []
            @laid_out_lines&.clear
            @paragraph_level = @continued_paragraph_level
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
