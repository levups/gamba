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
          # A dash set apart, " - ", starts a line only where ending the line before it would take one looser than the
          # tolerance: its demerits match such a line's.
          DASH_PENALTY = 1000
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
          # A line with no space to shrink, and the last line, drawn as wide as its words, get no such room: only the
          # rounding that sets the sums from the paragraph's start apart from the wrapper's from the line's, a few units
          # in the last place per word.
          ROUNDING_MARGIN_POINTS = 1e-9
          ROUNDING_MARGIN_PER_POINT = 1e-11

          # Where a line may end: after `offset` characters of the paragraph, `end_width` into it, the next line starting
          # `start_width` into it; the width and number of the spaces before the break and before the next line's start.
          Break = Struct.new(:offset, :end_width, :start_width, :space_width_before, :space_width_after, :spaces_before, :spaces_after, :penalty)

          # For each line but the last, how many characters of the paragraph it ends after and the width to wrap it at,
          # its spaces shrunk as far as they may: the wrapper measures a word broken at a soft hyphen afresh on the next
          # line, without the kerning across the break, so a line can come out a little wider than planned. nil when one
          # of its words is wider than a line: it is wrapped line by line, which breaks that word. Measuring stops at
          # such a word, which the wrapper would measure again with each of its syllables. The arranger is the box's own,
          # cloned with the fonts it falls back to. nil too when a word's font cannot measure it: the wrapper raises that
          # only if it reaches the word, which a box too short for the paragraph may never do.
          def self.lines(document:, arranger:, fragments:, width:, kerning:, hyphenated:)
            arranger = arranger.clone
            arranger.format_array = fragments
            segments = []
            # font_size restores the size of a fragment only when its block returns, not when measuring it raises.
            measured = document.save_font do
              PlannedLineWrap.new.wrap_line(document:, kerning:, width: Float::INFINITY, arranger:, disable_wrap_by_char: true, hyphenated:,
                segments:, word_width_limit: width)
              true
            rescue Errors::CannotFit
              # The paragraph's first word is wider than a line: measuring stops there, before any other.
              false
            rescue Arranger::BadFontFamily, Errors::UnknownFont, Errors::IncompatibleStringEncoding, Errors::PdfAViolation,
              Errors::PdfUaViolation, Fonts::TTF::Error, TrueType::Error, SystemCallError
              # What loading or measuring a face raises: a style or a glyph its font lacks, a face file missing or broken.
              false
            end
            new(segments).lines(width) if measured && arranger.finished?
          end

          def initialize(segments)
            @breaks = [Break.new(0, 0, 0, 0, 0, 0, 0, 0)]
            space_width = 0
            spaces = 0
            # Every space of a justified line widens or narrows by as much: none may shrink below nothing, the narrowest
            # of a paragraph set in several sizes included.
            @narrowest_space_width = Float::INFINITY
            previous_width = 0
            last_word = nil
            # Where the last text set with character spacing ends: the wrapper lets a line holding some come out a hair
            # wider than its box.
            @spaced_text_end_width = -Float::INFINITY
            segments.each do |text, offset, fit_width, width, spaced, leading_spacing|
              @spaced_text_end_width = width if spaced
              breaks = LineWrap::BREAKS_BY_ENCODING[text.encoding]
              if PlannedLineWrap.white_space?(text)
                if (count = text.count(" ")).positive?
                  space_width += width - previous_width
                  spaces += count
                  @narrowest_space_width = [@narrowest_space_width, (width - previous_width) / count].min
                end
                add_space_break(last_word, width, space_width, spaces) if last_word
              else
                # A word starting a line starts its own fragment there, without the character spacing it was measured
                # after.
                line_start = @breaks.last
                if line_start.start_width == previous_width
                  line_start.start_width += leading_spacing
                  line_start.penalty = DASH_PENALTY if text.start_with?("-")
                end
                last_word = Break.new(offset, width, width, space_width, space_width, spaces, spaces, 0)
                soft_hyphen = breaks.soft_hyphen && text.end_with?(breaks.soft_hyphen)
                if soft_hyphen || text.end_with?("-")
                  last_word.end_width = fit_width if soft_hyphen
                  last_word.penalty = HYPHEN_PENALTY
                  @breaks << last_word
                end
              end
              previous_width = width
            end
            @narrowest_space_width = 0 if @narrowest_space_width.infinite?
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
              lines << [line_end.offset, width + shrink(@breaks[start], line_end) + FIT_MARGIN_POINTS]
              start = index
            end
            # Wrapped a little wider than the rounding the plan allowed it, the last line holds what it was planned to.
            lines << [@breaks[last].offset, width + (2 * rounding_margin)]
          end

          private

          # A space after a word is where its line may end, unless the word ends at a hyphen, already one: the next line
          # starts past the space either way.
          def add_space_break(last_word, width, space_width, spaces)
            @breaks << last_word unless @breaks.last.equal?(last_word)
            last_word.start_width = width
            last_word.space_width_after = space_width
            last_word.spaces_after = spaces
            # A word ending at a hyphen breaks at the space after it as freely as any other: "pre- and post-war", " - ".
            last_word.penalty = 0
          end

          def rounding_margin
            @rounding_margin ||= ROUNDING_MARGIN_POINTS + (@breaks.last.end_width * ROUNDING_MARGIN_PER_POINT)
          end

          def shrink(start, line_end)
            (line_end.spaces_before - start.spaces_after) * @narrowest_space_width * SHRINK_PER_SPACE_WIDTH
          end

          # Whether a line from start to line_end fits, its spaces shrunk, or before them its trailing ones.
          def reaches?(start, line_end, width)
            [line_end.end_width, line_end.start_width].min - start.start_width - shrink(start, line_end) <= width + overrun_tolerance(start)
          end

          # How far a line may come out wider than the box and still be taken: the wrapper takes one exactly as wide as
          # its width but no wider, unless it holds spaced text.
          def overrun_tolerance(start)
            (@spaced_text_end_width > start.start_width) ? LineWrap::SPACED_WIDTH_TOLERANCE_POINTS + rounding_margin : rounding_margin
          end

          # How far its spaces stretch or shrink, as TeX's badness, 0 for the last line, which is not justified, and for a
          # line as wide as the box; nil when it does not fit.
          def line_badness(start, line_end, width, last_line)
            slack = width - (line_end.end_width - start.start_width)
            tolerance = overrun_tolerance(start)
            return (-slack > tolerance) ? nil : 0 if last_line
            return 0 if (-tolerance..0).cover?(slack)

            if slack.negative?
              shrink = shrink(start, line_end)
              return if -slack > shrink - FIT_MARGIN_POINTS

              100 * (-slack / shrink)**3
            else
              stretch = (line_end.space_width_before - start.space_width_after) * STRETCH_PER_SPACE_WIDTH
              stretch.positive? ? 100 * (slack / stretch)**3 : slack * UNSTRETCHABLE_BADNESS_PER_POINT
            end
          end
        end
      end
    end
  end
end
