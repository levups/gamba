# frozen_string_literal: true

module Gamba
  module TrueType
    # A unicode cmap subtable's code ranges, each code's glyph worked out when text first asks for it: twelve bytes
    # of a format 12 cmap may map every code point, which a Hash of them all would hold as tens of megabytes.
    class Cmap
      # Codes kept looked up per font, a few hundred kilobytes: a text's alphabet, even a CJK one, fits. Codes past
      # it are searched for again at each lookup.
      MAXIMUM_CACHED_CODES = 0x4000

      # ranges: [first code, last code] pairs, in the subtable's order; glyph_for: the glyph of a code in the range
      # at that index.
      def self.glyph_by_code(ranges, glyph_count, glyph_for)
        cmap = new(ranges, glyph_count, glyph_for)
        Hash.new do |glyph_by_code, code|
          glyph = cmap.glyph(code)
          glyph_by_code[code] = glyph if glyph_by_code.size < MAXIMUM_CACHED_CODES
          glyph
        end
      end

      # Walked in order, a later range overwrites an earlier one: each run of codes between two range bounds
      # belongs to the last range covering it. Painting them costs at most the codes the ranges cover, which
      # File::MAXIMUM_CMAP_CODES bounds.
      def initialize(ranges, glyph_count, glyph_for)
        @glyph_count = glyph_count
        @glyph_for = glyph_for
        @bounds = ranges.flat_map { |first, last| [first, last + 1] }.sort!.uniq
        @range_by_segment = Array.new(@bounds.size)
        ranges.each_with_index do |(first, last), range|
          (@bounds.bsearch_index { _1 >= first }...@bounds.bsearch_index { _1 > last }).each { @range_by_segment[_1] = range }
        end
      end

      # The glyph of a code, 0 for a code the cmap leaves out or a glyph past the font's last.
      def glyph(code)
        # The Hash this replaces read 0 for any key.
        return 0 unless code.is_a?(Integer)

        following = @bounds.bsearch_index { _1 > code } || @bounds.size
        return 0 if following.zero?

        range = @range_by_segment[following - 1]
        return 0 unless range

        glyph = @glyph_for.call(range, code)
        (glyph < @glyph_count) ? glyph : 0
      end
    end
  end
end
