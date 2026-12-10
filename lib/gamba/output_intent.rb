# frozen_string_literal: true

require "stringio"

module Gamba
  # The printing condition a document is made for, given by its ICC profile (ISO 32000-1 §14.11.5): what a press
  # prints DeviceCMYK, DeviceRGB or DeviceGray colours as, and what preflight tools and proofs read. Written with
  # Prawn::Document.new(output_intent: "coated.icc"), or a hash naming the condition as well; PDF/A writes its sRGB one.
  class OutputIntent
    OPTIONS = %i[profile identifier condition registry info].freeze
    COMPONENTS_BY_COLOR_SPACE = {"GRAY" => 1, "RGB " => 3, "CMYK" => 4}.freeze
    # A printer's profile, or a display's for RGB output: what PDF/X accepts as destination profile.
    DEVICE_CLASSES = %w[prtr mntr].freeze
    HEADER_BYTES = 128
    # The PDF version that reads each minor version of ICC 4 (ISO 32000-1 Table 67); output intents need PDF 1.4.
    # ICC 4.3 and 4.4 are read from PDF 2.0 only, which Gamba does not write.
    PDF_VERSION_BY_ICC_4_MINOR = {0 => 1.5, 1 => 1.6, 2 => 1.7}.freeze
    OUTPUT_INTENTS_PDF_VERSION = 1.4

    attr_reader :profile, :components, :pdf_version

    # nil or false for none; a profile (a path or an IO), or a hash of OPTIONS with profile: in it.
    def self.from_option(option)
      case option
      when nil, false then nil
      when Hash
        unknown = option.keys - OPTIONS
        raise ArgumentError, "output_intent takes #{OPTIONS.join(", ")}, not #{unknown.join(", ")}" unless unknown.empty?
        raise ArgumentError, "output_intent needs profile:, the ICC profile's path or an IO" unless option.key?(:profile)

        new(**option)
      else new(profile: option)
      end
    end

    # PDF/A's: sRGB, the colour space its documents paint in.
    def self.pdf_a
      new(profile: StringIO.new(PdfA::SrgbProfile.bytes), subtype: :GTS_PDFA1)
    end

    # identifier is the condition's name, a registered one such as "FOGRA39" with registry: "http://www.color.org";
    # it defaults to the profile's description, as do info and the condition's human-readable name.
    def initialize(profile:, identifier: nil, condition: nil, registry: nil, info: nil, subtype: :GTS_PDFX)
      @profile = read(profile)
      check_header
      @pdf_version = pdf_version_for(@profile.getbyte(8), @profile.getbyte(9) >> 4)
      {identifier:, condition:, registry:, info:}.each { |name, value| check_text(name, value) }
      profile_name = description unless identifier && info
      @identifier = identifier || profile_name || "Custom"
      @condition = condition
      @registry = registry
      @info = info || profile_name || @identifier
      @subtype = subtype
    end

    # The output intent dictionary, its profile written as the given stream.
    def dictionary(profile_reference)
      {
        Type: :OutputIntent, S: @subtype, OutputConditionIdentifier: Signing.text(@identifier), OutputCondition: @condition && Signing.text(@condition),
        RegistryName: @registry && Signing.text(@registry), Info: Signing.text(@info), DestOutputProfile: profile_reference
      }.compact
    end

    private

    def read(profile)
      bytes = if profile.is_a?(String) || profile.is_a?(Pathname)
        raise ArgumentError, "output_intent's profile is bytes, not a path: give them as StringIO.new(bytes)" if profile.to_s.include?("\0")
        raise ArgumentError, "output_intent's profile #{profile} not found" unless File.file?(profile)

        File.binread(profile)
      elsif profile.respond_to?(:read)
        # A text-mode File would transcode the profile as it reads it.
        profile.binmode if profile.respond_to?(:binmode)
        rewind(profile)
        profile.read
      elsif profile.respond_to?(:download)
        profile.download
      else
        raise ArgumentError, "output_intent's profile is #{profile.inspect}: give the ICC profile's path or an IO"
      end
      raise ArgumentError, "output_intent's profile is empty" if bytes.nil? || bytes.empty?

      bytes.b
    end

    def rewind(io)
      io.rewind if io.respond_to?(:rewind)
    rescue Errno::ESPIPE # a pipe, read from where it stands
      nil
    end

    # Written as UTF-16 unless ASCII, so it must convert to Unicode.
    def check_text(name, value)
      return if value.nil?
      raise ArgumentError, "output_intent's #{name} is #{value.inspect}: give a string" unless value.is_a?(String) && !value.empty?

      value.encode(Encoding::UTF_16BE) unless value.ascii_only?
    rescue EncodingError
      raise ArgumentError, "output_intent's #{name} is #{value.inspect}: give a string in an encoding Ruby converts to Unicode, such as UTF-8"
    end

    def check_header
      unless @profile.bytesize >= HEADER_BYTES + 4 && @profile.byteslice(36, 4) == "acsp"
        raise ArgumentError, "output_intent's profile is not an ICC profile: its header has no acsp signature"
      end
      declared = @profile.unpack1("N")
      raise ArgumentError, "output_intent's profile is cut short: #{@profile.bytesize} bytes of the #{declared} its header declares" if declared > @profile.bytesize

      space = @profile.byteslice(16, 4)
      @components = COMPONENTS_BY_COLOR_SPACE.fetch(space) do
        raise ArgumentError, "output_intent's profile is for the colour space #{space.inspect}: give a CMYK, RGB or gray one"
      end

      device_class = @profile.byteslice(12, 4)
      raise ArgumentError, "output_intent's profile is of the class #{device_class.inspect}: give a printer's (prtr) or a display's (mntr)" unless DEVICE_CLASSES.include?(device_class)
    end

    def pdf_version_for(major, minor)
      case major
      when 2 then OUTPUT_INTENTS_PDF_VERSION
      when 4
        PDF_VERSION_BY_ICC_4_MINOR.fetch(minor) do
          raise ArgumentError, "output_intent's profile is ICC 4.#{minor}: PDF 1.7 reads ICC up to 4.2, and Gamba writes PDF 1.7 at most"
        end
      else raise ArgumentError, "output_intent's profile is ICC version #{major}: PDF reads versions 2 and 4"
      end
    end

    # The profile's own name: its desc tag, in ICC 2's textDescriptionType or ICC 4's multiLocalizedUnicodeType
    # (first record), nil when it has none that reads. Every offset and length is the file's word: each read is
    # bounded by the tag, and the tag by the file.
    def description
      count = @profile.unpack1("N", offset: HEADER_BYTES)
      return nil if HEADER_BYTES + 4 + (12 * count) > @profile.bytesize

      entry = (HEADER_BYTES + 4).step(by: 12).take(count).find { @profile.byteslice(_1, 4) == "desc" }
      return nil unless entry

      offset, size = @profile.unpack("NN", offset: entry + 4)
      return nil if size < 12 || offset + size > @profile.bytesize

      name = description_text(@profile.byteslice(offset, size))&.strip
      name unless name.nil? || name.empty?
    end

    def description_text(tag)
      case tag.byteslice(0, 4)
      when "desc"
        length = tag.unpack1("N", offset: 8)
        return nil if 12 + length > tag.bytesize

        ascii = tag.byteslice(12, length).delete_suffix("\x00")
        ascii.encode(Encoding::UTF_8) if ascii.ascii_only?
      when "mluc"
        return nil if tag.bytesize < 28

        length, start = tag.unpack("NN", offset: 20)
        return nil if start + length > tag.bytesize || length.odd?

        begin
          String.new(tag.byteslice(start, length), encoding: Encoding::UTF_16BE).encode(Encoding::UTF_8)
        rescue EncodingError # a corrupt profile's unpaired surrogate
          nil
        end
      end
    end
  end
end
