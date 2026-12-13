# frozen_string_literal: true

module Gamba
  module Layout
    # How Gamba's own API draws a character its text's font lacks: in the first of the document's fallback fonts,
    # then of Gamba.last_resort_font, that has it, in the text's face when that font has it too. A character none
    # of them has raises, naming it. Gamba's own API draws in the boxes of AutomaticFallback.box, which Prawn's
    # API never does: there, a character the font lacks draws as an empty box, as in Prawn.
    module AutomaticFallback
      # Laid out by the text box itself: controls, and the break opportunities a Unicode font strips or hyphenates.
      LAID_OUT = /[\p{Cc}\u200B\u00AD]/
      INVISIBLE = /\p{Default_Ignorable_Code_Point}/
      NEVER_DRAWN = /\A(?:#{LAID_OUT}|#{INVISIBLE})+\z/
      ONLY_LAID_OUT = /\A#{LAID_OUT}+\z/
      SOFT_HYPHEN = "\u00AD"
      # Line and paragraph separators break lines, as a line feed does.
      SEPARATORS = /[\u2028\u2029]/
      SPACE = /\A\p{Zs}\z/
      NO_BREAK_SPACES = "\u00A0\u202F\u2007"
      # Registered only while a box of Gamba's own API uses it: Prawn's code never finds it in font_families.
      LAST_RESORT_FAMILY = "Gamba.last_resort_font"
      DROPPED = :dropped
      OWN = :own

      # A box of Prawn's box_class that draws this way, of a subclass built once: extending each box would give it a
      # class of its own, which YJIT compiles again and again. With extensions registered on box_class, the box
      # still extends this module, which keeps its place before them.
      def self.box(box_class, text, options)
        return box_class.new(text, options).extend(self) unless box_class.extensions.empty?

        BOX_CLASSES.fetch(box_class).new(text, options)
      end

      def self.covers?(font, text)
        font.glyphs_present?(text) || (font.unicode? && font.glyphs_present?(text.gsub(LAID_OUT, "")))
      end

      # The text in UTF-8, or nil when no encoding reads it: the font's normalize_encoding then names the problem.
      def self.utf8_or_nil(text)
        return (text.valid_encoding? ? text : nil) if text.encoding == ::Encoding::UTF_8

        text.encode(::Encoding::UTF_8)
      rescue ::Encoding::InvalidByteSequenceError, ::Encoding::UndefinedConversionError
        nil
      end

      # The last resort as a family of every face, with the features register_font gives a font, for the block only.
      def self.with_last_resort(document)
        file = Gamba.last_resort_font
        families = document.font_families
        return yield if file.nil? || families.key?(LAST_RESORT_FAMILY)

        families[LAST_RESORT_FAMILY] = last_resort_faces(file)
        begin
          yield
        ensure
          families.delete(LAST_RESORT_FAMILY)
        end
      end

      def self.last_resort_faces(file)
        (@last_resort_faces_by_file ||= {})[file] ||= begin
          face = {file:, features: Gamba::Document::DEFAULT_FONT_FEATURES}.freeze
          Styles::FRAGMENT_STYLES.keys.to_h { [_1, face] }.freeze
        end
      end

      # Bold or italic: the face a font was registered as, or else the one it declares (a TrueType font in its head
      # table, a standard one in its name), whichever call loaded it first.
      def self.face_of(font)
        style = font.options[:style]
        return style if style != :normal && Styles::FRAGMENT_STYLES.key?(style)

        bold, italic =
          if font.is_a?(Prawn::Fonts::TTF)
            [font.bold?, font.italic?]
          else
            [font.name.to_s.match?(/bold/i), font.name.to_s.match?(/italic|oblique/i)]
          end
        if bold && italic then :bold_italic
        elsif bold then :bold
        elsif italic then :italic
        else :normal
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
        arranger = Arranger.new(pdf, options)
        width = nil
        pdf.font_size(options[:size] || pdf.font_size) do
          arranger.consumed = box(Prawn::Text::Formatted::Box, formatted_text, options.merge(document: pdf)).send(:normalize_encoding)
          arranger.finalize_line
          width = arranger.line_width
        end
        width
      end

      # Prawn's arranger refuses to switch fonts in a text whose font has no family (a file, a single standard
      # face): a run of another font is drawn in that font all the same.
      class Arranger < Prawn::Text::Formatted::Arranger
        def apply_font_settings(fragment = nil, &block)
          AutomaticFallback.with_last_resort(@document) do
            state = fragment ? fragment.format_state : current_format_state
            font = state[:font]
            next super if font.nil? || @document.font.family

            styles = state[:styles]
            character_spacing = fragment ? fragment.character_spacing : (state[:character_spacing] || @document.character_spacing)
            @document.character_spacing(character_spacing) do
              @document.font(font, style: font_style(styles)) { apply_font_size(state[:size], styles, &block) }
            end
          end
        end
      end

      private

      def normalize_encoding
        @arranger = Arranger.new(@document, kerning: @options[:kerning]) unless @arranger.is_a?(Arranger)
        AutomaticFallback.with_last_resort(@document) { super }
      end

      def splits_by_font?
        true
      end

      def original_text
        super.each do |hash|
          text = hash[:text]
          hash[:text] = text.gsub(SEPARATORS, "\n") if text.encoding == ::Encoding::UTF_8 && text.valid_encoding? && SEPARATORS.match?(text)
        end
      end

      def fragments_by_fallback_font(hash)
        text = AutomaticFallback.utf8_or_nil(hash[:text])
        return hash unless text

        styles = Array(hash[:styles])
        style = @arranger.font_style(styles)
        family = hash[:font] || @document.font.family
        runs = @document.save_font do
          own_font = (hash[:font] || (family && style != :normal)) ? @document.font(family, style:) : @document.font
          return hash if AutomaticFallback.covers?(own_font, text)

          face = (style == :normal) ? AutomaticFallback.face_of(own_font) : style
          font_runs(text, own_font, face)
        end
        plain_styles = styles - %i[bold italic]
        runs.map do |(font, font_face), characters|
          next hash.merge(text: characters) if font == OWN

          hash.merge(text: characters, font:, styles: plain_styles + Styles::FRAGMENT_STYLES.fetch(font_face))
        end
      end

      # Runs of characters drawn in the same font: OWN, or a fallback family and its face. A grapheme cluster (a base
      # and its combining marks, an emoji and its joiners and selectors) is never split between fonts.
      def font_runs(text, own_font, face)
        font_and_drawn_by_cluster = {}
        pairs = []
        text.each_grapheme_cluster do |cluster|
          font, drawn =
            if NEVER_DRAWN.match?(cluster)
              [invisible_font(cluster, pairs.last&.first, own_font, face), cluster]
            else
              font_and_drawn_by_cluster[cluster] ||= visible_font(cluster, own_font, face)
            end
          pairs << [font, drawn] unless font == DROPPED
        end
        pairs.chunk_while { |previous, pair| previous[0] == pair[0] }.map { |run| [run[0][0], run.map(&:last).join] }
      end

      # The first font that draws the cluster, and the cluster as it draws it.
      def visible_font(cluster, own_font, face)
        drawing = first_font_drawing(cluster, own_font, face)
        return drawing if drawing
        # A space no font has is still a space, a no-break one kept from breaking.
        return [OWN, (NO_BREAK_SPACES.include?(cluster) && own_font.glyph_present?("\u00A0")) ? "\u00A0" : " "] if SPACE.match?(cluster)

        replacement_block = @document.missing_glyph_replacement
        return replaced_font(cluster, replacement_block.call(cluster), own_font, face) if replacement_block

        raise Prawn::Errors::IncompatibleStringEncoding, "#{described(cluster)} is in none of the fonts tried: #{tried_fonts(own_font)}. " \
          "Name a font that has it in fallback_fonts, or set Gamba.last_resort_font to one."
      end

      def first_font_drawing(text, own_font, face)
        drawn = drawn_cluster(own_font, text)
        return [OWN, drawn] if drawn

        fallback_faces(face).each do |family, family_face|
          drawn = drawn_cluster(@document.font(family, style: family_face), text)
          return [[family, family_face], drawn] if drawn
        end
        nil
      end

      # What missing_glyphs returned in place of the cluster, drawn in the first font that has it, or left out.
      def replaced_font(cluster, replacement, own_font, face)
        unless replacement.is_a?(String)
          raise ArgumentError, "missing_glyphs returned #{replacement.inspect} for #{described(cluster)}: return the String to draw in its place, \"\" to leave it out"
        end
        return [DROPPED, ""] if replacement.empty?

        first_font_drawing(replacement, own_font, face) ||
          raise(Prawn::Errors::IncompatibleStringEncoding, "missing_glyphs returned #{replacement.inspect} for #{described(cluster)}, and it is in none of the fonts tried either: #{tried_fonts(own_font)}")
      end

      def described(cluster)
        "#{cluster.inspect} (#{cluster.codepoints.map { format("U+%04X", _1) }.join(" ")})"
      end

      def tried_fonts(own_font)
        [own_font.family || own_font.name, *fallback_families].map { (_1 == LAST_RESORT_FAMILY) ? Gamba.last_resort_font.inspect : _1.inspect }.join(", ")
      end

      # The cluster whole, or composed when the font has only the precomposed character. Joiners and selectors need
      # no glyph: the font keeps those it has and leaves the others out, which would draw as empty boxes.
      def drawn_cluster(font, cluster)
        [cluster, cluster.unicode_normalize(:nfc)].uniq.each do |candidate|
          return candidate.gsub(INVISIBLE) { font.glyph_present?(_1) ? _1 : "" } if font.glyphs_present?(candidate.gsub(INVISIBLE, ""))
        end
        nil
      end

      # Never drawn: a Unicode font lays out controls and break opportunities itself, in the run before them when
      # that is a fallback run, so that a line still breaks there. Anything else stays with that run, or the text's
      # own font, when it holds it, and is dropped otherwise rather than pulling in a font.
      # A soft hyphen is drawn as a hyphen where a line breaks at it: in the first font that has one, the text's own
      # font first.
      def invisible_font(cluster, previous, own_font, face)
        if cluster == SOFT_HYPHEN
          hyphen_font = [OWN, previous || OWN, *fallback_faces(face)].find do |font|
            ((font == OWN) ? own_font : @document.font(font[0], style: font[1])).glyph_present?(cluster)
          end
          return hyphen_font if hyphen_font
        end
        candidates = (previous.nil? || previous == OWN) ? [OWN] : [previous, OWN]
        candidates.find do |font|
          candidate_font = (font == OWN) ? own_font : @document.font(font[0], style: font[1])
          candidate_font.glyphs_present?(cluster) || (candidate_font.unicode? && ONLY_LAID_OUT.match?(cluster))
        end || DROPPED
      end

      # Each fallback family in the text's face, or in its regular when it has not that face.
      def fallback_faces(face)
        @fallback_faces_by_face ||= {}
        @fallback_faces_by_face[face] ||= fallback_families.map do |family|
          faces = @document.font_families[family]
          [family, faces&.key?(face) ? face : :normal]
        end
      end

      def fallback_families
        @fallback_families ||= Gamba.last_resort_font ? [*@fallback_fonts, LAST_RESORT_FAMILY] : @fallback_fonts
      end

      class FormattedBox < Prawn::Text::Formatted::Box
        include AutomaticFallback

        def self.extensions = superclass.extensions
      end

      class TextBox < Prawn::Text::Box
        include AutomaticFallback

        def self.extensions = superclass.extensions
      end

      BOX_CLASSES = {Prawn::Text::Formatted::Box => FormattedBox, Prawn::Text::Box => TextBox}.freeze
    end
  end
end
