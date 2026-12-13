# frozen_string_literal: true

module Gamba
  module Prawn
    module Fonts
      # An OpenType font with CFF outlines, embedded as a Type0 font over a CIDFontType0: its character identifiers
      # are glyph indices, as a CFF program that is not CID-keyed requires (ISO 32000-1 §9.7.4.2).
      class OTF < TTF
        # A form field's default appearance names the composite font itself, its first subset: there is no simple
        # TrueType copy of CFF outlines.
        def typing_font_name
          identifier_for(0)
        end

        def typing_font_reference
          reference_for(0)
        end

        def encode_text(text, options = {})
          text = text.chomp
          runs =
            if @layout
              Array(shaped_runs(text, options[:kerning]))
            elsif options[:kerning]
              kern(text).map { |run| run.is_a?(Numeric) ? run : glyph_string(run) }
            else
              [glyph_string(text.codepoints)]
            end
          runs = space_out_words(runs, options[:word_spacing], options[:font_size]) if options[:word_spacing].to_f.nonzero?
          [[0, (runs.size == 1) ? runs.first : runs]]
        end

        private

        def glyph_string(codes)
          codes.map do |code|
            glyph = cmap[code]
            @code_by_glyph[glyph] ||= code
            glyph
          end.pack("n*")
        end

        # PDF word spacing (Tw) only reaches byte 32 of single-byte encodings (ISO 32000-1 §9.3.3): with two-byte
        # codes, each space gets the same shift as a TJ offset instead.
        def space_out_words(runs, word_spacing, font_size)
          space = glyph_string([32])
          # From the spacing as Tw would write it, rounded to five decimals, so spaces land where Prawn's do.
          offset = -(Float(PDF::Core.real(word_spacing)) * 1000.0 / font_size)
          runs.flat_map do |run|
            next [run] unless run.is_a?(String)

            pieces = []
            start = 0
            position = 0
            while (found = run.byteindex(space, position))
              # A match across two codes, the second byte of one and the first of the next, is no space.
              if found.odd?
                position = found + 1
                next
              end
              pieces << run.byteslice(start, found + 2 - start) << offset
              start = position = found + 2
            end
            pieces << run.byteslice(start..) if start < run.bytesize
            pieces
          end
        end

        def cluster_string(clusters)
          clusters.map do |glyph, codes|
            @code_by_glyph[glyph] ||= codes
            glyph
          end.pack("n*")
        end

        def embed(reference, _subset)
          @code_by_glyph ||= {}
          glyphs = [0, *@code_by_glyph.keys].uniq
          font_name = subset_font_name(glyphs)
          font_file = @document.ref!({Subtype: :CIDFontType0C}, Gamba::TrueType::CffSubset.new(@ttf.table("CFF ")).bytes(glyphs))
          descriptor = @document.ref!(
            Type: :FontDescriptor, FontName: font_name, FontBBox: bbox, Flags: pdf_flags, StemV: stem_v, ItalicAngle: italic_angle,
            Ascent: @ascender, Descent: @descender, CapHeight: cap_height, XHeight: x_height, FontFile3: font_file
          )
          widths = glyphs.sort.flat_map { |glyph| [glyph, [Integer(@ttf.advance_widths[glyph] * scale_factor)]] }
          descendant = @document.ref!(
            Type: :Font, Subtype: :CIDFontType0, BaseFont: font_name, FontDescriptor: descriptor, W: widths,
            CIDSystemInfo: {Registry: PDF::Core::LiteralString.new("Adobe"), Ordering: PDF::Core::LiteralString.new("Identity"), Supplement: 0}
          )
          reference.data.update(Subtype: :Type0, BaseFont: font_name, Encoding: :"Identity-H", DescendantFonts: [descendant],
            ToUnicode: @document.ref!({}, to_unicode_cmap(@code_by_glyph)))
        end
      end
    end
  end
end
