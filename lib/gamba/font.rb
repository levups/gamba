# frozen_string_literal: true

module Gamba
  module Prawn
    class Document
      DEFAULT_FONT_OPTIONS = {}.freeze
      BUILT_IN_FONT_FAMILIES = {
        "Courier" => {bold: "Courier-Bold", italic: "Courier-Oblique", bold_italic: "Courier-BoldOblique", normal: "Courier"},
        "Times-Roman" => {bold: "Times-Bold", italic: "Times-Italic", bold_italic: "Times-BoldItalic", normal: "Times-Roman"},
        "Helvetica" => {bold: "Helvetica-Bold", italic: "Helvetica-Oblique", bold_italic: "Helvetica-BoldOblique", normal: "Helvetica"}
      }.freeze

      def font(name = nil, options = DEFAULT_FONT_OPTIONS)
        return @font || font(@default_font_family || "Helvetica") if name.nil?
        raise Errors::NotOnPage if pages.empty? && !page.in_stamp_stream?

        new_font = find_font(name.to_s, options)
        if block_given?
          save_font do
            set_font(new_font, options[:size])
            yield
          end
        else
          set_font(new_font, options[:size])
        end
        @font
      end

      def font_size(points = nil)
        return @font_size unless points

        size_before_yield = @font_size
        @font_size = points
        return unless block_given?

        yield
        @font_size = size_before_yield
      end

      def font_size=(size)
        font_size(size)
      end

      def width_of(string, options = {})
        return width_of_string(string, options) unless options.key?(:inline_format)

        inline_format = options[:inline_format]
        arranger = Text::Formatted::Arranger.new(self, options)
        arranger.consumed = text_formatter.format(string, *(inline_format.is_a?(Array) ? inline_format : []))
        arranger.finalize_line
        arranger.line_width
      end

      def font_families
        @font_families ||= BUILT_IN_FONT_FAMILIES.transform_values(&:dup)
      end

      def set_font(font, size = nil)
        @font = font
        @font_size = size if size
      end

      # Without a font set yet, the default family is loaded only if something asks for it: text naming its own font
      # never does, so a default family registered later is found.
      def save_font
        original_font = @font
        original_size = @font_size
        yield
      ensure
        @font = original_font
        @font_size = original_size if original_size
      end

      def find_font(name, options = {})
        if font_families.key?(name)
          # Text that changes style looks the family up again, without them: each face carries its own position.
          if options[:variations] || options[:instance]
            raise ArgumentError, "variations: and instance: go with a font file; a family takes them per face, such as {file: \"Inter.ttf\", variations: {wght: 700}}"
          end

          family = name
          name = font_families[name][options[:style] || :normal]
          if name.is_a?(::Hash)
            options = options.merge(name)
            name = options[:file]
          end
        end
        # false, as `bold && {wght: 700}` gives, is left out as nil is: the same font, under the same key.
        options = options.except(:variations) if options[:variations] == false
        options = options.except(:instance) if options[:instance] == false
        key = "#{family}:#{name}:#{options[:font] || 0}:#{Array(options[:features]).join(",")}"
        if options[:variations] || options[:instance]
          TrueType::Instance.check_arguments(options[:variations], options[:instance])
          key = "#{key}:#{TrueType::Instance.cache_key(options[:variations])}:#{options[:instance]}"
        end
        return font_registry[key] = name if name.is_a?(Prawn::Font)

        font_registry[key] ||= Font.load(self, name, options.merge(family:))
      end

      def font_registry
        @font_registry ||= {}
      end

      private

      # The font set, nil until one is, and the size: what set_font takes back.
      def gamba_font_settings
        [@font, @font_size]
      end

      # Whether a font of the page already takes the identifiers F<number>.<subset>.
      def font_number_taken?(number)
        prefix = "F#{number}."
        page.fonts.keys.any? { _1.to_s.start_with?(prefix) }
      end

      def width_of_string(string, options = {})
        font_metric_cache.width_of(string, options)
      end

      def font_metric_cache
        @font_metric_cache ||= FontMetricCache.new(self)
      end
    end

    # A font as a document uses it: metrics scaled to the document's current size, and its PDF resource.
    class Font
      TO_UNICODE_ENTRIES_PER_BLOCK = 100

      attr_reader :name, :family, :options

      def self.load(document, source, options = {})
        case font_format(source, options)
        when "ttf" then outline_class(source, Fonts::TTF).new(document, source, options)
        when "otf" then outline_class(source, Fonts::OTF).new(document, source, options)
        when "dfont" then Fonts::DFont.new(document, source, options)
        when "ttc" then Fonts::TTC.new(document, source, options)
        else
          # The PDF's built-in fonts and AFM files have no variations, which would otherwise go unread.
          raise TrueType::Error, "Not a variable font: #{source} is an AFM font" if options[:variations] || options[:instance]

          Fonts::AFM.new(document, source, options)
        end
      end

      # Outlines decide, not the extension: a .otf may hold TrueType outlines, and a .ttf CFF ones.
      def self.outline_class(source, by_extension)
        case (source.respond_to?(:read) ? :unknown : Gamba::TrueType::File.open(source).outline_format)
        when :true_type then Fonts::TTF
        when :open_type then Fonts::OTF
        else by_extension
        end
      end

      def self.font_format(source, options)
        return options.fetch(:format, "ttf") if source.respond_to?(:read)

        case source.to_s
        when /\.ttf$/i, /\.woff2?$/i then "ttf"
        when /\.otf$/i then "otf"
        when /\.dfont$/i then "dfont"
        when /\.ttc$/i then "ttc"
        else "afm"
        end
      end

      def initialize(document, name, options = {})
        @document = document
        @name = name
        @options = options
        @family = options[:family]
        @identifier = generate_unique_id
        @references = {}
        @subset_name_cache = {}
        @full_font_embedding = options.key?(:subset) && !options[:subset]
      end

      def ascender
        @ascender / 1000.0 * size
      end

      def descender
        -@descender / 1000.0 * size
      end

      def line_gap
        @line_gap / 1000.0 * size
      end

      # How high capitals rise above the baseline, at the font's size.
      def capital_height
        normalized_capital_height / 1000.0 * size
      end

      def height_at(size)
        @normalized_height ||= (@ascender - @descender + @line_gap) / 1000.0
        @normalized_height * size
      end

      def height
        height_at(size)
      end

      # The string in the font's encoding, only to be measured: TTF reads a UTF-8 string as it is, without a copy.
      def measured_string(string)
        normalize_encoding(string)
      end

      def add_to_current_page(subset)
        @document.page.fonts[identifier_for(subset)] = reference_for(subset)
      end

      # The font object of a subset, written once per document: pages and form fields share it.
      def reference_for(subset)
        @references[subset] ||= register(subset)
      end

      def identifier_for(subset)
        @subset_name_cache[subset] ||= @full_font_embedding ? @identifier.to_sym : :"#{@identifier}.#{subset}"
      end

      def inspect
        "#{self.class.name}< #{name}: #{size} >"
      end

      def hash
        [self.class, name, family, variation].hash
      end

      def eql?(other)
        self.class == other.class && name == other.name && family == other.family && variation == other.variation && size == other.size
      end

      protected

      def variation
        @options.values_at(:variations, :instance)
      end

      def size
        @document.font_size
      end

      private

      def generate_unique_id
        font_count = @document.font_registry.size + 1
        font_count += 1 while @document.send(:font_number_taken?, font_count)
        :"F#{font_count}"
      end

      def to_unicode_cmap(codes_by_cid, code_bytes: 2)
        entries = codes_by_cid.map { |cid, codes| format("<%0*X> <%s>", code_bytes * 2, cid, Array(codes).pack("U*").encode(::Encoding::UTF_16BE).unpack1("H*").upcase) }
        blocks = entries.each_slice(TO_UNICODE_ENTRIES_PER_BLOCK).map { |block_entries| "#{block_entries.size} beginbfchar\n#{block_entries.join("\n")}\nendbfchar" }
        <<~CMAP
          /CIDInit /ProcSet findresource begin
          12 dict begin
          begincmap
          /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def
          /CMapName /Adobe-Identity-UCS def
          /CMapType 2 def
          1 begincodespacerange
          #{(code_bytes == 1) ? "<00> <FF>" : "<0000> <FFFF>"}
          endcodespacerange
          #{blocks.join("\n")}
          endcmap
          CMapName currentdict /CMap defineresource pop
          end
          end
        CMAP
      end
    end

    # Widths of strings, cached per font, size and options: text layout measures the same words again and again.
    # Nested hashes, so a lookup hashes the string only.
    class FontMetricCache
      def initialize(document)
        @document = document
        @width_by_string_by_settings = Hash.new { |cache, settings| cache[settings] = {} }.compare_by_identity
      end

      def width_of(string, options)
        font = options[:style] ? @document.find_font(@document.font.family, style: options[:style]) : @document.font
        encoded_string = font.measured_string(string)
        width = width_by_string(font, @document.font_size, options[:size], options[:kerning])[encoded_string] ||=
          font.compute_width_of(encoded_string, options)
        character_spacing = @document.character_spacing
        # Without spacing the glyphs need no counting, which ligatures make a shaping pass.
        return width if character_spacing.zero?

        character_count = @document.font.character_count(encoded_string)
        character_count.positive? ? width + (character_spacing * (character_count - 1)) : width
      end

      # Forgets the widths of each table grown past limit strings, in place: a document written as it is built
      # (Gamba.document(to:)) measures new words on every page, and keeps its memory flat.
      def trim(limit)
        @width_by_string_by_settings.each_value { |tables| tables.each_value { _1.clear if _1.size > limit } }
      end

      private

      # The table of the last settings stays at hand: the words of a paragraph are all measured with the same ones.
      def width_by_string(font, font_size, size, kerning)
        unless font.equal?(@last_font) && font_size.eql?(@last_font_size) && size.eql?(@last_size) && kerning.eql?(@last_kerning)
          @last_font, @last_font_size, @last_size, @last_kerning = font, font_size, size, kerning
          @last_width_by_string = @width_by_string_by_settings[font][[font_size, size, kerning]] ||= {}
        end
        @last_width_by_string
      end
    end
  end
end
