# frozen_string_literal: true

require "digest/md5"

module Gamba
  module Prawn
    module Fonts
      # A TrueType font, measured like Prawn measures it, embedded as one composite font per document: a Type0 font
      # with Identity-H encoding over a subset of the glyphs used.
      class TTF < Font
        class Error < StandardError
          DEFAULT_MESSAGE = "TTF font error"

          def initialize(message = DEFAULT_MESSAGE, font: nil)
            super((font && message == DEFAULT_MESSAGE) ? "TTF font error in font #{font}" : message)
          end
        end

        class NoUnicodeCMap < Error
          def initialize(message = "No unicode cmap found in font", font: nil)
            super(font ? "No unicode cmap found in font #{font}" : message)
          end
        end

        class NoPostscriptName < Error
          def initialize(message = "Can not detect a postscript name", font: nil)
            super(font ? "Can not detect a postscript name in font #{font}" : message)
          end
        end

        LINE_FEED = 10
        # FontDescriptor flags, ISO 32000-1 table 123.
        FIXED_PITCH_FLAG = 0x0001
        SERIF_FLAG = 0x0002
        SYMBOLIC_FLAG = 0x0004
        SCRIPT_FLAG = 0x0008
        NONSYMBOLIC_FLAG = 0x0020
        ITALIC_FLAG = 0x0040
        # OS/2 sFamilyClass high bytes of serif and script families.
        SERIF_FAMILY_CLASSES = [1, 2, 3, 4, 5, 7].freeze
        SCRIPT_FAMILY_CLASS = 10
        # As PDF reads WinAnsiEncoding (ISO 32000-1 annex D): 160 is the space and 173 the hyphen, by their glyph names.
        WIN_ANSI_CHARACTERS = AFM::WIN_ANSI_CODES_BY_BYTE.merge(160 => 32, 173 => 45).freeze

        attr_reader :ttf

        def initialize(document, name, options = {})
          super
          @ttf = read_ttf_file
          raise NoUnicodeCMap.new(font: name) unless @ttf.unicode_cmap?
          @code_by_glyph = {}

          @subset = Gamba::TrueType::Subset.new(@ttf)
          @cid_by_cluster = {}
          @layout = Gamba::TrueType::OpenTypeLayout.new(@ttf, options[:features]) if options[:features]&.any?
          # Single substitution features (tnum, smcp) change the glyph of a character, not the character each code
          # stands for in the subset and its ToUnicode map.
          @cmap = @layout ? @layout.glyph_by_code : @ttf.glyph_by_code
          @simple_subsets = Gamba::TrueType::SimpleSubsets.new(->(codes) { cmap[Array(codes).first] })
          @width_by_code = {}
          @ascender = Integer(@ttf.ascent * scale_factor)
          @descender = Integer(@ttf.descent * scale_factor)
          @line_gap = Integer(@ttf.line_gap * scale_factor)
        end

        def unicode?
          true
        end

        # One pass over the characters, adding each kerning offset before the character it precedes: the same
        # sums, in the same order, as measuring the runs of #kern.
        def compute_width_of(string, options = {})
          # measured_string hands UTF-8 over unchecked; widths are cached, so this runs once per string.
          raise Errors.invalid_text(string) unless string.valid_encoding?
          return shaped_width_of(string, options) if @layout

          scale = (options[:size] || size) / 1000.0
          kerning = options[:kerning]
          width = 0
          previous_glyph = nil
          string.each_codepoint do |code|
            glyph = cmap[code]
            if kerning && previous_glyph && (offset = @ttf.kerning_offset(previous_glyph, glyph))
              width -= -(offset * scale_factor)
            end
            width += character_width_by_code(code)
            previous_glyph = glyph
          end
          width * scale
        end

        def bbox
          @bbox ||= @ttf.header.to_h.values_at(:x_min, :y_min, :x_max, :y_max).map! { Integer(_1 * scale_factor) }
        end

        def has_kerning_data?
          @ttf.kerning?
        end

        def encode_text(text, options = {})
          text = text.chomp
          unless @layout
            return options[:kerning] ? encode_kerned_codepoints(text.codepoints) : @simple_subsets.encode_codepoints(text.codepoints, cmap)
          end

          encode_shaped(text.codepoints, options[:kerning])
        end

        def basename
          @basename ||= @ttf.postscript_name
        end

        def bold?
          @ttf.mac_style.anybits?(1)
        end

        def italic?
          @ttf.mac_style.anybits?(2)
        end

        def stem_v
          0
        end

        # The post table's Fixed italic angle, read the way Prawn reads it.
        def italic_angle
          @italic_angle ||= begin
            raw = @ttf.italic_angle_fixed
            if raw
              high = raw >> 16
              low = raw & 0xFF
              high = -((high ^ 0xFFFF) + 1) if high & 0x8000 != 0
              Float("#{high}.#{low}")
            else
              0
            end
          end
        end

        def cap_height
          @cap_height ||= @ttf.os2[:cap_height].to_i.then { |cap_height| cap_height.zero? ? @ascender : cap_height }
        end

        def x_height
          @ttf.os2[:x_height] || 0
        end

        def family_class
          @family_class ||= @ttf.os2[:family_class].to_i >> 8
        end

        def serif?
          SERIF_FAMILY_CLASSES.include?(family_class)
        end

        def script?
          family_class == SCRIPT_FAMILY_CLASS
        end

        def pdf_flags
          flags = SYMBOLIC_FLAG
          flags |= FIXED_PITCH_FLAG if @ttf.fixed_pitch?
          flags |= SERIF_FLAG if serif?
          flags |= SCRIPT_FLAG if script?
          flags |= ITALIC_FLAG if italic_angle != 0
          flags
        end

        def normalize_encoding(text)
          utf8 = begin
            text.encode(::Encoding::UTF_8)
          rescue
            # A Symbol has no encoding to check: it raises Prawn's error below.
            raise Errors.invalid_text(text) if text.is_a?(String) && !text.valid_encoding?

            raise Errors::IncompatibleStringEncoding,
              "Encoding #{text.encoding} can not be transparently converted to UTF-8. " \
              "Please ensure the encoding of the string you are attempting to use is set correctly"
          end
          # Encoding UTF-8 into UTF-8 copies the bytes as they are, valid or not.
          raise Errors.invalid_text(utf8) unless utf8.valid_encoding?

          utf8
        end

        def to_utf8(text)
          text.encode(::Encoding::UTF_8)
        end

        def measured_string(string)
          (string.encoding == ::Encoding::UTF_8) ? string : normalize_encoding(string)
        end

        def glyph_present?(character)
          character.valid_encoding? && cmap[character.codepoints.first].positive?
        end

        def glyphs_present?(text)
          text = text.encode(::Encoding::UTF_8) unless text.encoding == ::Encoding::UTF_8
          text.valid_encoding? && text.each_codepoint.all? { cmap[_1].positive? }
        rescue ::Encoding::InvalidByteSequenceError, ::Encoding::UndefinedConversionError
          false
        end

        # Glyphs, which character spacing applies to: fewer than characters once ligatures join some.
        def character_count(string)
          return string.length unless @layout

          count = 0
          @layout.each_glyph(string.codepoints) { count += 1 }
          count
        end

        # The name of the font a form field's default appearance names, which viewers draw what readers type in: a
        # simple font in WinAnsiEncoding holding the glyph of each of its characters, so typed Latin text keeps the
        # field's font whatever the values drawn, at a fraction of the whole font's size.
        def typing_font_name
          :"#{@identifier}.WinAnsi"
        end

        # Its font object, written once the field is: a field that raises leaves none.
        def typing_font_reference
          @typing_font_reference ||= @document.ref!(Type: :Font, BaseFont: basename.delete("\0").to_sym).tap do |reference|
            @document.before_render { embed_typing_font(reference) }
          end
        end

        private

        # A font whose OS/2 table gives no capital height has its ascender stand in.
        def normalized_capital_height
          @normalized_capital_height ||= @ttf.os2[:cap_height].to_i.then { |height| height.zero? ? @ascender : height * scale_factor }
        end

        def read_ttf_file
          Gamba::TrueType::File.open(@name, **variation_options)
        end

        # A variable font's position: variations: (axis tags and values) and instance: (a named instance's name).
        def variation_options
          @options.slice(:variations, :instance)
        end

        attr_reader :cmap

        def scale_factor
          @scale_factor ||= 1000.0 / @ttf.header.units_per_em
        end

        def character_width_by_code(code)
          return 0.0 if code == LINE_FEED

          @width_by_code[code] ||= Integer(@ttf.advance_widths[cmap[code]] * scale_factor)
        end

        # Runs of code points, separated by the kerning offset between two glyphs, in thousandths of the font size.
        def kern(string)
          runs = []
          string.each_codepoint do |code|
            if runs.empty?
              runs << [code]
            elsif (offset = @ttf.kerning_offset(cmap[runs.last.last], cmap[code]))
              runs << -(offset * scale_factor) << [code]
            else
              runs.last << code
            end
          end
          runs
        end

        def glyph_string(codes)
          cluster_string(codes.map { |code| [cmap[code], code] })
        end

        # One character identifier per cluster of characters, in order of first use (0 stays .notdef): characters
        # sharing a glyph keep their own Unicode value for text extraction, a ligature all of its characters.
        def cluster_string(clusters)
          clusters.map do |glyph, codes|
            @cid_by_cluster[codes] ||= begin
              (@glyph_by_cid ||= [0]) << glyph
              @glyph_by_cid.size - 1
            end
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

            run.b.scan(/../mn).slice_after(space).flat_map { |codes| (codes.last == space) ? [codes.join, offset] : [codes.join] }
          end
        end

        def shaped_width_of(string, options)
          width = 0
          previous_glyph = nil
          codes = string.codepoints
          @layout.each_glyph(codes) do |glyph, index, length|
            if options[:kerning] && previous_glyph && (offset = kerning_between(previous_glyph, glyph))
              width += offset * scale_factor
            end
            width += (length == 1 && codes[index] == LINE_FEED) ? 0.0 : Integer(@ttf.advance_widths[glyph] * scale_factor)
            previous_glyph = glyph
          end
          width * ((options[:size] || size) / 1000.0)
        end

        def shaped_runs(text, kerning)
          clusters = @layout.shape(text.codepoints)
          return cluster_string(clusters) unless kerning

          runs = []
          run = []
          clusters.each do |cluster|
            if run.any? && (offset = kerning_between(run.last[0], cluster[0]))
              runs << cluster_string(run) << -(offset * scale_factor)
              run = []
            end
            run << cluster
          end
          runs << cluster_string(run)
        end

        def kerning_between(left, right)
          return @ttf.kerning_offset(left, right) unless @layout

          @layout.kerning(left, right) || (@ttf.kerning_offset(left, right) unless options[:features].include?(:kern))
        end

        def encode_kerned_codepoints(codepoints)
          encoded = []
          run_start = 0
          previous_glyph = nil
          codepoints.each_with_index do |code, index|
            glyph = cmap[code]
            if previous_glyph && (offset = @ttf.kerning_offset(previous_glyph, glyph))
              merge_encoded_parts(encoded, @simple_subsets.encode_codepoints(codepoints[run_start...index], cmap))
              encoded.last[1] = Array(encoded.last[1]) << -(offset * scale_factor)
              run_start = index
            end
            previous_glyph = glyph
          end
          merge_encoded_parts(encoded, @simple_subsets.encode_codepoints(codepoints[run_start..], cmap))
        end

        # Runs of one subset merge into the previous part when it is of the same subset, as in Prawn's TJ arrays.
        # Each glyph's code straight into the parts of its run, with no cluster built for it: text is drawn glyph by
        # glyph, and most glyphs stand for one character.
        def encode_shaped(codes, kerning)
          encoded = []
          run = []
          previous_glyph = nil
          @layout.each_glyph(codes) do |glyph, index, length|
            if kerning && previous_glyph && (offset = kerning_between(previous_glyph, glyph))
              merge_encoded_parts(encoded, run)
              encoded.last[1] = Array(encoded.last[1]) << -(offset * scale_factor)
              run = []
            end
            @simple_subsets.append_cluster(run, glyph, Gamba::TrueType::OpenTypeLayout.cluster_codes(codes, index, length))
            previous_glyph = glyph
          end
          merge_encoded_parts(encoded, run)
        end

        def merge_encoded_parts(encoded, parts)
          return encoded if parts.empty?

          if encoded.any? && parts.first[0] == encoded.last[0]
            encoded.last[1] << parts.shift[1]
          end
          encoded.concat(parts)
        end

        def register(subset)
          reference = @document.ref!(Type: :Font, BaseFont: basename.delete("\0").to_sym)
          @document.before_render { embed(reference, subset) }
          reference
        end

        # A simple TrueType font of single-byte codes, as Prawn embeds them: a font program with a Mac Roman cmap
        # from those codes to its glyphs, widths per code, and a ToUnicode map.
        def embed(reference, subset_index)
          subset = @simple_subsets[subset_index]
          program = Gamba::TrueType::Subset.new(@ttf)
          # Glyphs numbered as TTFunk numbers them, by character code then components: TrueType hinting can depend
          # on glyph indices, and a different order rasterizes differently in MuPDF.
          subset.glyph_by_code.sort.each { |_code, glyph| program.glyph_for(glyph) unless glyph.zero? }
          program.add_components(subset.glyph_by_code.values.uniq.sort!)
          glyph_by_code = subset.glyph_by_code.transform_values { program.glyph_for(_1) }
          mac_roman_cmap = [0, 1, 1, 0, 12, 0, 262, 0].pack("n4 N n3") + Array.new(256) { |code| glyph_by_code[code] || 0 }.pack("C*")
          font_name = subset_font_name(program.original_glyphs)
          descriptor = font_descriptor(program, program.bytes("cmap" => mac_roman_cmap), font_name, pdf_flags)
          first_code, last_code = subset.glyph_by_code.keys.minmax
          widths = (first_code..last_code).map do |code|
            glyph = subset.glyph_by_code[code]
            glyph ? Integer(@ttf.advance_widths[glyph] * scale_factor) : 0
          end
          codes_by_code = subset.code_by_cluster.each_with_object({}) { |(codes, code), map| map[code] ||= Array(codes) }
          reference.data.update(Subtype: :TrueType, BaseFont: font_name, FontDescriptor: descriptor, FirstChar: first_code, LastChar: last_code,
            Widths: @document.ref!(widths), ToUnicode: @document.ref!({}, to_unicode_cmap(codes_by_code, code_bytes: 1)))
        end

        # program's extremes are those of font_bytes, the program it built.
        def font_descriptor(program, font_bytes, font_name, flags)
          font_file = @document.ref!({Length1: font_bytes.bytesize}, font_bytes)
          # An instance's glyphs move past the default's extremes, which head keeps: its box is that of those embedded.
          font_bbox = @ttf.variation_coordinates ? program.extremes.map { _1 * scale_factor }.then { |x_min, y_min, x_max, y_max| [x_min.floor, y_min.floor, x_max.ceil, y_max.ceil] } : bbox
          @document.ref!(
            Type: :FontDescriptor, FontName: font_name, FontBBox: font_bbox, Flags: flags, StemV: stem_v, ItalicAngle: italic_angle,
            Ascent: @ascender, Descent: @descender, CapHeight: cap_height, XHeight: x_height, FontFile2: font_file
          )
        end

        # A non-symbolic TrueType font in WinAnsiEncoding: a font program whose Microsoft Unicode cmap maps each
        # character of the encoding to its glyph, and the widths of codes 32 to 255.
        # Embedded once, however many times the document renders.
        def embed_typing_font(reference)
          return if reference.data.key?(:Subtype)

          glyph_by_character = WIN_ANSI_CHARACTERS.values.to_h { [_1, @ttf.glyph_by_code[_1]] }.select { |_character, glyph| glyph.positive? }
          program, font_bytes, font_name = begin
            typing_font_program(glyph_by_character)
          rescue Gamba::TrueType::Error, *Gamba::TrueType::File::MALFORMED_FONT_ERRORS
            # A glyph whose outline or metrics do not read is left out, rather than fail every form drawn in the font.
            glyph_by_character.select! { |_character, glyph| typing_glyph_reads?(glyph) }
            typing_font_program(glyph_by_character)
          end
          descriptor = font_descriptor(program, font_bytes, font_name, (pdf_flags & ~SYMBOLIC_FLAG) | NONSYMBOLIC_FLAG)
          widths = (32..255).map do |code|
            glyph = glyph_by_character[WIN_ANSI_CHARACTERS[code]]
            glyph ? Integer(@ttf.advance_widths[glyph] * scale_factor) : 0
          end
          reference.data.update(Subtype: :TrueType, BaseFont: font_name, FontDescriptor: descriptor, FirstChar: 32, LastChar: 255,
            Widths: @document.ref!(widths), Encoding: :WinAnsiEncoding)
        end

        # The program, its bytes and its name, glyphs numbered by character, with a Unicode cmap.
        def typing_font_program(glyph_by_character)
          program = Gamba::TrueType::Subset.new(@ttf)
          glyph_by_character.sort.each { |_character, glyph| program.glyph_for(glyph) }
          program.add_components(glyph_by_character.values.uniq.sort!)
          font_name = subset_font_name(program.original_glyphs)
          [program, program.bytes("cmap" => Gamba::TrueType::Subset.unicode_cmap(glyph_by_character.transform_values { program.glyph_for(_1) })), font_name]
        end

        # Whether a program of the glyph alone builds: without the tables copied whole, whose size would multiply by
        # the glyphs checked.
        def typing_glyph_reads?(glyph)
          Gamba::TrueType::Subset.new(@ttf).tap { _1.glyph_for(glyph) }.tap { _1.add_components([glyph]) }.bytes({}, [])
          true
        rescue Gamba::TrueType::Error, *Gamba::TrueType::File::MALFORMED_FONT_ERRORS
          false
        end

        def subset_font_name(glyphs)
          :"#{subset_tag_for(glyphs)}+#{basename.delete("\0")[0, 33]}"
        end

        # Six capital letters derived from the glyphs kept, as ISO 32000-1 §9.6.4 asks of a subset's name.
        def subset_tag_for(glyphs)
          # Two instances of one variable font, drawing the same glyphs, still need different tags (ISO 32000-1 §9.6.4).
          tag = Digest::MD5.digest(glyphs.pack("n*") + (@ttf.variation_coordinates&.to_a&.inspect || "")).bytes.first(6).map! { |byte| ("A".ord + (byte % 26)).chr }.join
          # MuPDF takes a font named DF… or DLC… for a DynaLab one and forces its hinting, which moves its glyphs.
          tag.start_with?("DF", "DLC") ? tag.chars.rotate.join : tag
        end
      end

      class TTC < TTF
        def self.font_names(file)
          collection = ::File.binread(file)
          raise Gamba::TrueType::Error, "Not a TrueType collection: #{file}" unless collection.start_with?(Gamba::TrueType::File::COLLECTION_TAG)

          # Each font's offset takes 4 bytes after the 12-byte header: a larger count is the file lying.
          font_count = [collection.unpack1("@8 N").to_i, (collection.bytesize - 12) / 4].min.clamp(0..)
          Array.new(font_count) { |index| Gamba::TrueType::File.new(collection, index:).font_name }
        end

        private

        def read_ttf_file
          index = @options[:font].is_a?(Numeric) ? @options[:font] : self.class.font_names(@name).index(@options[:font]) || 0
          Gamba::TrueType::File.open(@name, index:, **variation_options)
        end
      end

      class DFont < TTF
        private

        def read_ttf_file
          Gamba::TrueType::File.open(@name, index: @options[:font] || 0, resource: true, **variation_options)
        end
      end
    end

    class Font
      AFM = Fonts::AFM
      TTF = Fonts::TTF
      TTC = Fonts::TTC
      DFont = Fonts::DFont
    end
  end
end
