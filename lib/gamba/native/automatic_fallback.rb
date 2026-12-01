# frozen_string_literal: true

module Gamba
  module Layout
    # How Gamba's own API draws a character its text's font lacks: in the first of the document's fallback fonts,
    # then of Gamba.last_resort_font, that has it, in the text's face when that font has it too. A character none
    # of them has raises, naming it. Prawn's text boxes take it on by extending this module, which Prawn's API
    # never does: there, a character the font lacks draws as an empty box, as in Prawn.
    module AutomaticFallback
      # Laid out by the text box itself, whatever the font.
      LAYOUT_CHARACTERS = "\n\r\t"
      INVISIBLE = /\p{Default_Ignorable_Code_Point}/
      STYLES_BY_FACE = {normal: [], bold: [:bold], italic: [:italic], bold_italic: %i[bold italic]}.freeze
      DROPPED = :dropped
      OWN = :own

      def self.covers?(font, text)
        font.glyphs_present?(text) || font.glyphs_present?(text.delete(LAYOUT_CHARACTERS))
      end

      # The text in UTF-8, or nil when no encoding reads it: the font's normalize_encoding then names the problem.
      def self.utf8_or_nil(text)
        return (text.valid_encoding? ? text : nil) if text.encoding == ::Encoding::UTF_8

        text.encode(::Encoding::UTF_8)
      rescue ::Encoding::InvalidByteSequenceError, ::Encoding::UndefinedConversionError
        nil
      end

      # A text whose font is a file or a single standard face has no family, and Prawn's arranger refuses to switch
      # fonts in it: the run's font is put on first, so that the switch happens inside a family.
      module Arranger
        def apply_font_settings(fragment = nil, &)
          font = fragment ? fragment.font : current_format_state[:font]
          return super if font.nil? || @document.font.family

          @document.font(font) { super }
        end
      end

      # Prawn's table cell measures its text in one font: a native one measures each run in the font it is drawn in,
      # at the cell's size.
      def self.width_of(pdf, text, text_options)
        inline_format = text_options[:inline_format]
        formatted_text =
          if inline_format
            pdf.text_formatter.format(text, *(inline_format.is_a?(Array) ? inline_format : []))
          else
            [{text:}]
          end
        options = text_options.except(:inline_format)
        arranger = Prawn::Text::Formatted::Arranger.new(pdf, options).extend(Arranger)
        width = nil
        pdf.font_size(options[:size] || pdf.font_size) do
          arranger.consumed = Prawn::Text::Formatted::Box.new(formatted_text, options.merge(document: pdf)).extend(self).send(:normalize_encoding)
          arranger.finalize_line
          width = arranger.line_width
        end
        width
      end

      private

      def normalize_encoding
        @arranger.extend(Arranger)
        super
      end

      def splits_by_font?
        true
      end

      def fragments_by_fallback_font(hash)
        text = AutomaticFallback.utf8_or_nil(hash[:text])
        return [hash] unless text

        styles = Array(hash[:styles])
        style = @arranger.font_style(styles)
        family = hash[:font] || @document.font.family
        runs = @document.save_font do
          own_font = (hash[:font] || (family && style != :normal)) ? @document.font(family, style:) : @document.font
          return [hash] if AutomaticFallback.covers?(own_font, text)

          face = (style == :normal) ? (own_font.options[:style] || :normal) : style
          font_runs(text, own_font, face)
        end
        plain_styles = styles - %i[bold italic]
        runs.map do |(font, font_face), characters|
          next hash.merge(text: characters) if font == OWN

          hash.merge(text: characters, font:, styles: plain_styles + STYLES_BY_FACE.fetch(font_face))
        end
      end

      # Runs of characters drawn in the same font: OWN, or a fallback family and its face.
      def font_runs(text, own_font, face)
        font_by_character = {}
        pairs = []
        text.each_char do |character|
          font =
            if INVISIBLE.match?(character)
              invisible_font(character, pairs.last&.first, own_font, face)
            else
              font_by_character[character] ||= visible_font(character, own_font, face)
            end
          pairs << [font, character] unless font == DROPPED
        end
        pairs.chunk_while { |previous, pair| previous[0] == pair[0] }.map { |run| [run[0][0], run.map(&:last).join] }
      end

      def visible_font(character, own_font, face)
        return OWN if LAYOUT_CHARACTERS.include?(character) || own_font.glyph_present?(character)

        fallback = automatic_fallback_faces(face).find { |family, family_face| @document.font(family, style: family_face).glyph_present?(character) }
        return fallback if fallback

        tried = [own_font.family || own_font.name, *automatic_fallback_fonts].map(&:inspect).join(", ")
        raise Prawn::Errors::IncompatibleStringEncoding, "#{character.inspect} (U+#{format("%04X", character.ord)}) is in none of the fonts tried: #{tried}. " \
          "Name a font that has it in fallback_fonts, or set Gamba.last_resort_font to one."
      end

      # Never seen, so kept with its neighbour when a font of the text can hold it, and dropped otherwise.
      def invisible_font(character, previous, own_font, face)
        [previous || OWN, OWN, *automatic_fallback_faces(face)].find do |font|
          (font == OWN) ? own_font.glyph_present?(character) : @document.font(font[0], style: font[1]).glyph_present?(character)
        end || DROPPED
      end

      # Each fallback family in the text's face, or in its regular when it has not that face.
      def automatic_fallback_faces(face)
        @automatic_fallback_faces ||= {}
        @automatic_fallback_faces[face] ||= automatic_fallback_fonts.map do |family|
          faces = @document.font_families[family]
          [family, faces&.key?(face) ? face : :normal]
        end
      end

      # The last resort font is a family of its own file, every face drawn with it.
      def automatic_fallback_fonts
        @automatic_fallback_fonts ||= begin
          file = Gamba.last_resort_font
          @document.font_families[file] ||= STYLES_BY_FACE.keys.to_h { [_1, file] } if file
          [*@fallback_fonts, file].compact
        end
      end
    end
  end
end
