# frozen_string_literal: true

module Gamba
  module Prawn
    module Fonts
      # The 14 standard PDF fonts, measured from Adobe's AFM files and written in WinAnsiEncoding.
      class AFM < Font
        BUILT_INS = %w[
          Courier Helvetica Times-Roman Symbol ZapfDingbats Courier-Bold Courier-Oblique Courier-BoldOblique Times-Bold
          Times-Italic Times-BoldItalic Helvetica-Bold Helvetica-Oblique Helvetica-BoldOblique
        ].freeze
        METRICS_BY_PATH = {}
        METRICS_LOCK = Mutex.new
        # The character each byte of WinAnsiEncoding stands for, the bytes it leaves undefined left out.
        WIN_ANSI_CODES_BY_BYTE = [*32..126, *128..255].filter_map do |byte|
          character = byte.chr.force_encoding(::Encoding::Windows_1252).encode(::Encoding::UTF_8, undef: :replace, replace: "")
          [byte, character.ord] unless character.empty?
        end.to_h.freeze

        Metrics = Data.define(:width_by_byte, :kerning_by_byte_pair, :attributes)

        class << self
          attr_accessor :hide_m17n_warning
        end
        self.hide_m17n_warning = false

        def self.metrics_path
          @metrics_path ||= ENV["METRICS"]&.split(":") ||
            [".", "/usr/lib/afm", "/usr/local/lib/afm", "/usr/openwin/lib/fonts/afm", "#{Prawn::DATADIR}/fonts"]
        end

        attr_reader :attributes

        def initialize(document, name, options = {})
          name ||= options[:family]
          unless BUILT_INS.include?(name)
            suggestion = Gamba::Suggestion.for(name, BUILT_INS + document.font_families.keys)
            raise Errors::UnknownFont, "#{name} (#{options[:style] || "normal"}) is not a known font#{suggestion}."
          end
          if document.pdf_a? || document.pdf_ua?
            error, standard = document.pdf_ua? ? [Errors::PdfUaViolation, "PDF/UA"] : [Errors::PdfAViolation, "PDF/A"]
            raise error, "#{standard} embeds every font, which #{name}, a standard PDF font, cannot be: use a TrueType or OpenType font"
          end

          super
          file_name = @name.end_with?(".afm") ? @name : "#{@name}.afm"
          file_name = find_font(file_name) unless file_name.start_with?("/")
          metrics = METRICS_LOCK.synchronize { METRICS_BY_PATH[file_name] ||= parse_afm(file_name) }
          @width_by_byte = metrics.width_by_byte
          @kerning_by_byte_pair = metrics.kerning_by_byte_pair
          @attributes = metrics.attributes
          @ascender = Integer(@attributes.fetch("ascender", "0"), 10)
          @descender = Integer(@attributes.fetch("descender", "0"), 10)
          @line_gap = Float(bbox[3] - bbox[1]) - (@ascender - @descender)
        end

        def unicode?
          false
        end

        def bbox
          @bbox ||= @attributes["fontbbox"].split(/\s+/).map { Integer(_1) }
        end

        def compute_width_of(string, options = {})
          scale = (options[:size] || size) / 1000.0
          return unscaled_width_of(string) * scale unless options[:kerning]

          width = 0
          last_byte = nil
          string.each_byte do |byte|
            offset = last_byte && @kerning_by_byte_pair[(last_byte << 8) | byte]
            width += offset if offset
            width += @width_by_byte[byte]
            last_byte = byte
          end
          width * scale
        end

        def has_kerning_data?
          !@kerning_by_byte_pair.empty?
        end

        def normalize_encoding(text)
          text.encode(::Encoding::Windows_1252)
        rescue ::Encoding::InvalidByteSequenceError, ::Encoding::UndefinedConversionError => error
          raise Errors.invalid_text(text) unless text.valid_encoding?

          character = error.respond_to?(:error_char) ? error.error_char : nil
          named = " #{character.inspect} (U+#{format("%04X", character.ord)}) is not one of them." if character&.valid_encoding?
          raise Errors::IncompatibleStringEncoding,
            "Your document includes text that's not compatible with the Windows-1252 character set.#{named}\n" \
            "If you need full UTF-8 support, use external fonts instead of PDF's built-in fonts.\n"
        end

        def to_utf8(text)
          text.encode(::Encoding::UTF_8)
        end

        def measured_string(string)
          (string.encoding == ::Encoding::Windows_1252) ? string : normalize_encoding(string)
        end

        def character_count(string)
          string.length
        end

        def encode_text(text, options = {})
          [[0, options[:kerning] ? kern(text) : text]]
        end

        def glyph_present?(character)
          !normalize_encoding(character).nil?
        rescue Errors::IncompatibleStringEncoding
          false
        end

        def glyphs_present?(text)
          text.ascii_only? || glyph_present?(text)
        end

        # WinAnsiEncoding draws a soft hyphen as a hyphen, which text extraction then reads as one. A text box that
        # hyphenates gives the font a ToUnicode map, which Prawn's standard fonts never have, to keep the soft
        # hyphens apart (ISO 32000-1 §14.8.2.2.3).
        def map_soft_hyphen
          return if symbolic? || @soft_hyphen_mapped

          @soft_hyphen_mapped = true
          @references.each_value { add_to_unicode(_1) }
        end

        private

        # Symbol and ZapfDingbats have no capitals: their ascender stands in.
        def normalized_capital_height
          Integer(@attributes.fetch("capheight", @ascender.to_s), 10)
        end

        def register(_subset)
          dictionary = {Type: :Font, Subtype: :Type1, BaseFont: name.to_sym}
          dictionary[:Encoding] = :WinAnsiEncoding unless symbolic?
          reference = @document.ref!(dictionary)
          add_to_unicode(reference) if @soft_hyphen_mapped
          reference
        end

        def add_to_unicode(reference)
          reference.data[:ToUnicode] = @document.ref!({}, to_unicode_cmap(WIN_ANSI_CODES_BY_BYTE, code_bytes: 1))
        end

        def symbolic?
          attributes["characterset"] == "Special"
        end

        def find_font(file)
          directory = self.class.metrics_path.find { |path| File.exist?("#{path}/#{file}") }
          raise Errors::UnknownFont, "Couldn't find the font: #{file} in any of:\n#{self.class.metrics_path.join("\n")}" unless directory

          "#{directory}/#{file}"
        end

        # Runs of bytes, separated by the kerning offset between two of them, in thousandths of the font size.
        def kern(string)
          runs = ["".b]
          last_byte = nil
          string.each_byte do |byte|
            offset = last_byte && @kerning_by_byte_pair[(last_byte << 8) | byte]
            runs << -offset << "".b if offset
            runs.last << byte
            last_byte = byte
          end
          runs.map! { |run| run.is_a?(String) ? run.force_encoding(::Encoding::Windows_1252) : run }
        end

        def unscaled_width_of(string)
          string.each_byte.sum { @width_by_byte[_1] }
        end

        def parse_afm(file_name)
          width_by_name = {}
          kerning_by_name_pair = {}
          attributes = {}
          sections = []
          File.foreach(file_name) do |line|
            if (section = line[/^Start(\w+)/, 1])
              sections.push(section)
            elsif line.start_with?("End")
              sections.pop
            else
              case sections
              when %w[FontMetrics CharMetrics]
                next unless /^CH?\s/.match?(line)

                width_by_name[line[/\bN\s+(\.?\w+)\s*;/, 1]] = Integer(line[/\bWX\s+(\d+)\s*;/, 1], 10)
              when %w[FontMetrics KernData KernPairs]
                next unless line =~ /^KPX\s+(\.?\w+)\s+(\.?\w+)\s+(-?\d+)/

                kerning_by_name_pair[[$1, $2]] = Integer($3, 10)
              when %w[FontMetrics KernData TrackKern], %w[FontMetrics Composites]
                next
              else
                next unless line =~ /(^\w+)\s+(.*)/

                key = $1.downcase
                attributes[key] = attributes[key] ? [*attributes[key], $2] : $2
              end
            end
          end

          byte_by_name = Encoding::WinAnsi::CHARACTERS.each_with_index.to_h
          kerning_by_byte_pair = kerning_by_name_pair.each_with_object({}) do |((left, right), offset), table|
            left_byte = byte_by_name[left]
            right_byte = byte_by_name[right]
            table[(left_byte << 8) | right_byte] = offset if left_byte && right_byte
          end
          width_by_byte = Encoding::WinAnsi::CHARACTERS.map { width_by_name.fetch(_1, 0) }
          Metrics.new(width_by_byte: width_by_byte.freeze, kerning_by_byte_pair: kerning_by_byte_pair.freeze, attributes: attributes.freeze)
        end
      end
    end
  end
end
