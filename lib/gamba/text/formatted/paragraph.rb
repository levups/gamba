# frozen_string_literal: true

module Gamba
  module Prawn
    module Text
      module Formatted
        # Where the lines of a justified paragraph break, chosen over the whole paragraph as TeX does (Knuth and Plass,
        # "Breaking Paragraphs into Lines", 1981) rather than line by line, so that its spaces stretch or shrink about as
        # much on every line. Its words are measured once, by the line wrapper itself at an unbounded width.
        class Paragraph
          # TeX's \linepenalty and \hyphenpenalty (\exhyphenpenalty too). Its badness stops at 10,000, which would leave
          # every loose line of a narrow column alike: here it grows on, and a line of one word that cannot stretch,
          # left with room to spare, costs more than any other.
          LINE_PENALTY = 10
          HYPHEN_PENALTY = 50
          UNSTRETCHABLE_BADNESS_PER_POINT = 1e12
          # How far a space stretches before it looks loose, and how far it may shrink: TeX's 1/6 em and 1/9 em on its
          # 1/3 em space. The last line keeps its spaces whole, as it is not justified.
          STRETCH_PER_SPACE_WIDTH = 0.5
          SHRINK_PER_SPACE_WIDTH = 1 / 3.0
          # TeX's \tolerance: a line looser than this is left out, unless it is the longest that fits. Looser lines
          # only come before it, so the search for a line's end stops there and stays linear in a long paragraph.
          TOLERANCE = 1000
          # Room left for the line wrapper, which sums the widths of a line's words in another order than here.
          FIT_MARGIN_POINTS = 0.0001

          # Where a line may end: after `offset` characters of the paragraph, `end_width` into it, the next line starting
          # `start_width` into it; the spaces stretching before the break and after the next line's start.
          Break = Struct.new(:offset, :end_width, :start_width, :space_width_before, :space_width_after, :penalty)

          # For each line but the last, how many characters of the paragraph it ends after and the width to wrap it at,
          # its spaces unshrunk; nil when one of its words is wider than a line: it is wrapped line by line, which breaks
          # that word. Measuring stops at such a word, which the wrapper would measure again with each of its syllables.
          def self.lines(document:, fragments:, width:, kerning:, hyphenated:)
            arranger = Arranger.new(document, kerning:)
            arranger.format_array = fragments
            segments = []
            LineWrap.new.wrap_line(document:, kerning:, width: Float::INFINITY, arranger:, disable_wrap_by_char: true, hyphenated:, segments:,
              word_width_limit: width)
            new(segments).lines(width) if arranger.finished?
          rescue Errors::CannotFit
            nil
          end

          def initialize(segments)
            @breaks = [Break.new(0, 0, 0, 0, 0, 0)]
            space_width = 0
            previous_width = 0
            last_word = nil
            segments.each do |text, offset, fit_width, width|
              breaks = LineWrap::BREAKS_BY_ENCODING[text.encoding]
              if text.match?(breaks.white_space_pattern)
                space_width += width - previous_width if text.include?(" ")
                add_space_break(last_word, width, space_width) if last_word
              else
                last_word = Break.new(offset, width, width, space_width, space_width, 0)
                if breaks.soft_hyphen && text.end_with?(breaks.soft_hyphen)
                  @breaks << last_word.tap { _1.end_width = fit_width }
                  last_word.penalty = HYPHEN_PENALTY
                elsif text.end_with?("-")
                  @breaks << last_word.tap { _1.penalty = HYPHEN_PENALTY }
                end
              end
              previous_width = width
            end
            @breaks.pop if last_word && @breaks.last.equal?(last_word)
            @breaks << (last_word || @breaks.first)
          end

          def lines(width)
            last = @breaks.size - 1
            demerits = Array.new(last, Float::INFINITY) << 0
            next_break = []
            farthest = last
            (last - 1).downto(0) do |index|
              start = @breaks[index]
              farthest -= 1 while farthest > index + 1 && !reaches?(start, @breaks[farthest], width)
              farthest.downto(index + 1) do |candidate|
                line_end = @breaks[candidate]
                badness = line_badness(start, line_end, width, candidate == last)
                next unless badness

                total = (LINE_PENALTY + badness)**2 + line_end.penalty**2 + demerits[candidate]
                if total < demerits[index]
                  demerits[index] = total
                  next_break[index] = candidate
                end
                break if badness > TOLERANCE && candidate < farthest
              end
            end
            return if demerits.first.infinite?

            lines = []
            start = 0
            while (index = next_break[start]) != last
              line_end = @breaks[index]
              lines << [line_end.offset, [width, line_end.end_width - @breaks[start].start_width + FIT_MARGIN_POINTS].max]
              start = index
            end
            lines
          end

          private

          # A space after a word is where its line may end, unless the word ends at a hyphen, already one: the next line
          # starts past the space either way.
          def add_space_break(last_word, width, space_width)
            @breaks << last_word unless @breaks.last.equal?(last_word)
            last_word.start_width = width
            last_word.space_width_after = space_width
          end

          # Whether a line from start to line_end fits, its spaces shrunk, or before them its trailing ones.
          def reaches?(start, line_end, width)
            reach = (line_end.end_width < line_end.start_width) ? line_end.end_width : line_end.start_width
            reach - start.start_width - (line_end.space_width_before - start.space_width_after) * SHRINK_PER_SPACE_WIDTH <= width
          end

          # How far its spaces stretch or shrink, as TeX's badness, 0 for the last line, which is not justified; nil
          # when it does not fit.
          def line_badness(start, line_end, width, last_line)
            slack = width - (line_end.end_width - start.start_width)
            return (slack < FIT_MARGIN_POINTS) ? nil : 0 if last_line

            space_width = line_end.space_width_before - start.space_width_after
            if slack.negative?
              shrink = space_width * SHRINK_PER_SPACE_WIDTH
              return if -slack > shrink - FIT_MARGIN_POINTS

              100 * (-slack / shrink)**3
            else
              stretch = space_width * STRETCH_PER_SPACE_WIDTH
              stretch.positive? ? 100 * (slack / stretch)**3 : slack * UNSTRETCHABLE_BADNESS_PER_POINT
            end
          end
        end
      end
    end
  end
end
