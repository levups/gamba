# frozen_string_literal: true

module Gamba
  module Prawn
    module Fonts
      # An OpenType font with CFF outlines, embedded as a Type0 font over a CIDFontType0: its character identifiers
      # are glyph indices, as a CFF program that is not CID-keyed requires (ISO 32000-1 §9.7.4.2).
      class OTF < TTF
        def encode_text(text, options = {})
          text = text.chomp
          clusters = arabic_clusters(text, options[:shaping])
          return encode_arabic(clusters, options) if clusters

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

        # A character identifier is a glyph index, so a glyph has one ToUnicode entry wherever it is drawn: the
        # characters it was shaped from. Glyphs whose typed characters differ, a haraka sorted or left after a
        # ligature, give them as /ActualText, in drawing order as the glyphs around them: readers reverse a
        # right-to-left run as a whole.
        def encode_arabic(clusters, options)
          previous_glyph = nil
          clusters.slice_when { |left, right| retyped?(left) != retyped?(right) }.map do |group|
            runs = Array(cluster_runs(group, options[:kerning]))
            if options[:kerning] && previous_glyph && (offset = kerning_between(previous_glyph, group.first[0]))
              runs.unshift(-(offset * scale_factor))
            end
            previous_glyph = group.last[0]
            runs = space_out_words(runs, options[:word_spacing], options[:font_size]) if options[:word_spacing].to_f.nonzero?
            chunk = [0, (runs.size == 1) ? runs.first : runs]
            next chunk unless retyped?(group.first)

            chunk << group.flat_map { Array(_1[1]) }.pack("U*")
          end
        end

        def retyped?(cluster)
          cluster[1] != cluster[2]
        end

        def cluster_string(clusters)
          clusters.map do |glyph, codes, shaped_from|
            @code_by_glyph[glyph] ||= shaped_from || codes
            glyph
          end.pack("n*")
        end

        def embed(reference, _subset)
          @code_by_glyph ||= {}
          glyphs = [0, *@code_by_glyph.keys].uniq
          font_name = :"#{subset_tag_for(glyphs)}+#{basename.delete("\0")[0, 33]}"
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
