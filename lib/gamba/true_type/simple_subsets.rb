# frozen_string_literal: true

module Gamba
  module TrueType
    # Characters of a TrueType font split into simple fonts of single-byte codes, laid out as Prawn lays them
    # (through TTFunk) so every reader renders them the same way: the first subset codes characters in Mac Roman,
    # the next ones take 223 characters each, from code 33. Every subset holds the space at 32, for word spacing: like
    # TTFunk, a space stays in the subset of the character before it.
    class SimpleSubsets
      Subset = Struct.new(:code_by_cluster, :glyph_by_code, :next_code, :codes_by_code) do
        def full?
          next_code > 255
        end
      end

      SPACE = 32
      SPACE_CLUSTER = [SPACE].freeze
      FIRST_FREE_CODE = 33

      def initialize(glyph_for_cluster)
        @glyph_for_cluster = glyph_for_cluster
        @location_by_cluster = {}
        @subsets = [Subset.new({SPACE => SPACE}, {SPACE => glyph_for_cluster.call([SPACE])}, nil, {SPACE => SPACE_CLUSTER})]
      end

      def size
        @subsets.size
      end

      def [](index)
        @subsets[index]
      end

      # [[subset index, bytes], …] for clusters of characters, each cluster [glyph, codes].
      def encode(clusters)
        parts = []
        clusters.each { |glyph, codes| append_cluster(parts, glyph, codes) }
        parts
      end

      # Adds one cluster's code to parts: [[subset index, bytes], …]. A glyph other than the one the cmap gives its
      # characters, such as an Arabic letter's joining form, takes a key of its own.
      def append_cluster(parts, glyph, codes, key = codes)
        if !parts.empty? && (codes == SPACE || codes == SPACE_CLUSTER) && glyph == @subsets[0].glyph_by_code[SPACE]
          parts.last[1] << SPACE
        else
          append(parts, *(@location_by_cluster[key] ||= code_for([glyph, codes], key)))
        end
      end

      # The same for single characters, by code point: the common case, where a character already given its code
      # costs a single hash access, and its glyph is only looked up the first time.
      def encode_codepoints(codepoints, glyph_by_code)
        parts = []
        codepoints.each do |codepoint|
          if codepoint == SPACE && !parts.empty?
            parts.last[1] << SPACE
          else
            index, code = @location_by_cluster[codepoint] ||= code_for([glyph_by_code[codepoint], codepoint])
            append(parts, index, code)
          end
        end
        parts
      end

      private

      # Consecutive characters of one subset share a part, as in Prawn's TJ arrays.
      def append(parts, index, code)
        last = parts.last
        if last.nil? || last[0] != index
          parts << [index, code.chr(::Encoding::BINARY)]
        else
          last[1] << code
        end
      end

      def code_for(cluster, key = cluster[1])
        glyph, codes = cluster
        mac_roman = mac_roman_code(codes) if key.equal?(codes)
        if mac_roman
          @subsets[0].code_by_cluster[key] ||= mac_roman.tap do
            @subsets[0].glyph_by_code[mac_roman] = glyph
            @subsets[0].codes_by_code[mac_roman] = Array(codes)
          end
          return [0, mac_roman]
        end

        @subsets.each_with_index.drop(1).each do |subset, index|
          code = subset.code_by_cluster[key]
          return [index, code] if code
        end
        subset_index = @subsets.rindex { |subset| subset.next_code && !subset.full? } || begin
          @subsets << Subset.new({[SPACE] => SPACE, SPACE => SPACE}, {SPACE => @glyph_for_cluster.call([SPACE])}, FIRST_FREE_CODE, {SPACE => SPACE_CLUSTER})
          @subsets.size - 1
        end
        subset = @subsets[subset_index]
        code = subset.next_code
        subset.code_by_cluster[key] = code
        subset.glyph_by_code[code] = glyph
        subset.codes_by_code[code] = Array(codes)
        subset.next_code += 1
        [subset_index, code]
      end

      def mac_roman_code(codes)
        codes = Array(codes)
        return unless codes.size == 1

        [codes.first].pack("U").encode(::Encoding::MacRoman).getbyte(0)
      rescue ::Encoding::UndefinedConversionError
        nil
      end
    end
  end
end
