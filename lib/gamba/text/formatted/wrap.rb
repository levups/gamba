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
                disable_wrap_by_char: @disable_wrap_by_char, hyphenated: !@hyphenation.nil?, bidi: @direction == :auto)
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
            @arranger.fragments.replace([])

            accumulated_width = 0
            drawn_fragments = []
            word_break = @document.tagged? && line_ends_between_words?(fragments_this_line.last, newline)
            if @direction == :auto
              fragments_this_line = bidi_fragments(fragments_this_line, word_break, newline)
              @paragraph_level = @bidi_paragraph = nil if newline
            else
              fragments_this_line.reverse! if @direction == :rtl
              fragments_this_line.last.word_break_after = true if word_break
            end
            fragments_this_line.each do |fragment|
              fragment.default_direction = @direction
              drawn_fragment = [fragment, accumulated_width, @line_wrap.width, word_spacing]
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
            @bidi_paragraph = bidi_paragraph(fragments, newline) if @bidi_paragraph.nil?
            @paragraph_level = @bidi_paragraph ? @bidi_paragraph.paragraph_level : 0
            @line_direction = @paragraph_level.odd? ? :rtl : :ltr
            @align = (@line_direction == :rtl) ? :right : :left if @auto_align
            texts = fragments.map { Bidi.utf8(_1.bidi_text) }
            unless @bidi_paragraph && texts.each_with_index.all? { |text, index| text&.length == fragments[index].bidi_text.length }
              fragments.last.word_break_after = true if word_break
              return fragments
            end

            line = texts.join
            levels = @bidi_paragraph.next_line_levels(line) || Bidi.text_levels(line, @paragraph_level)
            # The directional formatting characters set the levels, then leave the line: its fragments draw without.
            visible_line = Bidi.without_formatting_characters(line)
            unless visible_line.equal?(line)
              levels = levels.zip(line.each_char).filter_map { |level, character| level unless Bidi::FORMATTING_CHARACTERS.match?(character) }
              line = visible_line
              texts = texts.map { Bidi.without_formatting_characters(_1) }
            end
            runs = level_runs(fragments, texts, levels)
            order = Bidi.visual_order(runs.map(&:last))
            # A link reads its words as written, once: the first piece drawn of its fragments holds them all.
            link_by_fragment = {}.compare_by_identity
            text_by_link = {}.compare_by_identity
            fragments.each_with_index do |fragment, fragment_index|
              target = link_target(fragment)
              previous = fragments[fragment_index - 1] if fragment_index.positive?
              link = (target && previous && link_target(previous) == target) ? link_by_fragment[previous] : fragment
              link_by_fragment[fragment] = link
              (text_by_link[link] ||= +"") << texts[fragment_index]
            end
            first_index_by_link = {}.compare_by_identity
            last_index_by_fragment = {}.compare_by_identity
            order.each do |index|
              first_index_by_link[link_by_fragment[runs[index].first]] ||= index
              last_index_by_fragment[runs[index].first] = index
            end
            drawn = order.map do |index|
              fragment = runs[index].first
              link = link_by_fragment[fragment]
              logical_text = (first_index_by_link[link] == index) ? text_by_link[link] : ""
              bidi_piece(*runs[index], line, logical_text:, last: last_index_by_fragment[fragment] == index)
            end
            drawn.each { _1.word_break_after = false }
            drawn.last.word_break_after = true if word_break
            drawn
          end

          def link_target(fragment)
            fragment.link || fragment.anchor || fragment.local
          end

          # Each fragment cut where its level changes: the fragment, where the piece starts in the line, its length
          # and its level. A fragment without text keeps its place, at the level of the text before it.
          def level_runs(fragments, texts, levels)
            level_runs = []
            offset = 0
            fragments.each_with_index do |fragment, fragment_index|
              length = texts[fragment_index].length
              if length.zero?
                level_runs << [fragment, offset, 0, offset.positive? ? levels[offset - 1] : @paragraph_level]
                next
              end

              levels[offset, length].each_with_index.chunk_while { |(level, _), (next_level, _)| level == next_level }.each do |run|
                level_runs << [fragment, offset + run.first[1], run.size, run.first[0]]
              end
              offset += length
            end
            level_runs
          end

          # A piece of a fragment, drawn reversed and mirrored at an odd level, a grapheme at a time: combining marks
          # stay after their letter. Each piece but the last drawn of its fragment keeps the character spacing its
          # last glyph had in the fragment, measured whole.
          def bidi_piece(fragment, start, length, level, line, logical_text:, last:)
            if length == fragment.text.length && (length.zero? || level.even?)
              fragment.logical_text = logical_text
              return fragment
            end

            text = line[start, length]
            text = mirrored(fragment, text.grapheme_clusters.reverse.join) if level.odd?
            encoding = fragment.text.encoding
            text = text.encode(encoding) unless encoding == ::Encoding::UTF_8
            piece = Fragment.new(text, fragment.format_state.except(:exclude_trailing_white_space, :normalized_soft_hyphen, :direction), @document)
            piece.logical_text = logical_text
            @arranger.measure(piece)
            # The line keeps the width it was wrapped at.
            piece.width = piece.width + fragment.character_spacing unless last
            piece.word_spacing = fragment.word_spacing
            piece
          end

          # Rules X1 to I2 over the paragraph, from this line to its end, read once: isolates and embeddings may span
          # fragments, lines and boxes. A line ending on a newline ends its paragraph: what follows is the next one's.
          # False for a left-to-right paragraph nothing reorders.
          def bidi_paragraph(fragments, newline)
            texts = fragments.map(&:original_text)
            (newline ? [] : @arranger.unconsumed).each do |hash|
              break if hash[:text] == "\n"

              texts << hash[:text]
            end
            paragraph = texts.filter_map { Bidi.utf8(_1) }.join
            Bidi.reorders?(paragraph) && Bidi::ParagraphLines.new(paragraph, nil)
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
            # Each box reads the lines of a paragraph it goes on with from where the box before it stopped.
            @bidi_paragraph = @continued_paragraph&.dup
            @paragraph_level = nil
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
