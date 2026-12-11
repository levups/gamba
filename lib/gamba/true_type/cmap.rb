# frozen_string_literal: true

module Gamba
  module TrueType
    # A unicode cmap subtable's code ranges, each code's glyph worked out when text first asks for it: twelve bytes
    # of a format 12 cmap may map every code point, which a Hash of them all would hold as tens of megabytes.
    class Cmap
      # Codes kept looked up per font, a few hundred kilobytes: a text's alphabet, even a CJK one, fits. Once full,
      # the cache starts again from the codes text asks for next.
      MAXIMUM_CACHED_CODES = 0x4000

      # ranges: [first code, last code, value] in the subtable's order, glyph_for: the glyph of a code from its
      # range's value. Walked in order, a later range overwrites an earlier one.
      def initialize(ranges, glyph_count, glyph_for)
        @glyph_count = glyph_count
        @glyph_for = glyph_for
        ranges = ranges.reject { |first, last| last < first }
        # Ranges that do not overlap map the same codes in any order; overlapping ones need theirs to tell which wins.
        sorted = ranges.sort_by(&:first)
        disjoint = sorted.each_cons(2).all? { |(_, last, _), (first, _, _)| last < first }
        @firsts, @lasts, @values = (disjoint ? sorted : painted(ranges)).transpose.then { _1.empty? ? [[], [], []] : _1 }
      end

      # The glyph of each code, looked up when text first asks for it.
      def glyph_by_code
        Hash.new do |glyph_by_code, code|
          # The Hash this replaces read 0 for any key.
          next 0 unless code.is_a?(Integer)

          glyph = glyph(code)
          next glyph if glyph.zero?

          glyph_by_code.clear if glyph_by_code.size >= MAXIMUM_CACHED_CODES
          glyph_by_code[code] = glyph
        end
      end

      # The glyph of a code, 0 for a code the cmap leaves out or a glyph past the font's last.
      def glyph(code)
        following = @firsts.bsearch_index { _1 > code } || @firsts.size
        return 0 if following.zero? || code > @lasts[following - 1]

        glyph = @glyph_for.call(@values[following - 1], code)
        (glyph < @glyph_count) ? glyph : 0
      end

      private

      # Overlapping ranges, as only crafted fonts have them, cut at every bound into runs of codes, each
      # given to the last range covering it. Painting them costs at most the codes they cover, which
      # File::MAXIMUM_CMAP_CODES bounds.
      def painted(ranges)
        bounds = ranges.flat_map { |first, last| [first, last + 1] }.sort!.uniq
        run_by_bound = bounds.each_with_index.to_h
        range_by_run = Array.new(bounds.size)
        ranges.each do |range|
          first, last = range
          (run_by_bound[first]...run_by_bound[last + 1]).each { range_by_run[_1] = range }
        end
        range_by_run.each_with_index.filter_map { |range, run| [bounds[run], bounds[run + 1] - 1, range[2]] if range }
      end
    end
  end
end
