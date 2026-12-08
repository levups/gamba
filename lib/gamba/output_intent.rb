# frozen_string_literal: true

module Gamba
  # The printing condition a document is made for, given by its ICC profile (ISO 32000-1 §14.11.5): what a press
  # prints DeviceCMYK, DeviceRGB or DeviceGray colours as, and what preflight tools and proofs read. Written with
  # Prawn::Document.new(output_intent: "coated.icc"), or a hash naming the condition as well.
  class OutputIntent
    OPTIONS = %i[profile identifier condition registry info].freeze
    COMPONENTS_BY_COLOR_SPACE = {"GRAY" => 1, "RGB " => 3, "CMYK" => 4}.freeze
    # A printer's profile, or a display's for RGB output: what PDF/X accepts as destination profile.
    DEVICE_CLASSES = %w[prtr mntr].freeze
    HEADER_SIZE = 128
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

    # identifier is the condition's name, a registered one such as "FOGRA39" with registry: "http://www.color.org";
    # it defaults to the profile's description, as do info and the condition's human-readable name.
    def initialize(profile:, identifier: nil, condition: nil, registry: nil, info: nil)
      @profile = read(profile)
      check_header
      @components = COMPONENTS_BY_COLOR_SPACE.fetch(@profile.byteslice(16, 4))
      @pdf_version = pdf_version_for(@profile.getbyte(8), @profile.getbyte(9) >> 4)
      {identifier:, condition:, registry:, info:}.each do |name, value|
        raise ArgumentError, "output_intent's #{name} is #{value.inspect}: give a string" if !value.nil? && (!value.is_a?(String) || value.empty?)
      end
      description = self.class.description(@profile)
      @identifier = identifier || description || "Custom"
      @condition = condition
      @registry = registry
      @info = info || description || @identifier
    end

    # The output intent dictionary, its profile written as the given stream.
    def dictionary(profile_reference)
      {
        Type: :OutputIntent, S: :GTS_PDFX, OutputConditionIdentifier: text(@identifier), OutputCondition: @condition && text(@condition),
        RegistryName: @registry && text(@registry), Info: text(@info), DestOutputProfile: profile_reference
      }.compact
    end

    # The profile's own name: its desc tag, in ICC 2's textDescriptionType or ICC 4's multiLocalizedUnicodeType
    # (first record), nil when it has none that reads. Every offset and length is the file's word: each read is
    # bounded by the tag, and the tag by the file.
    def self.description(profile)
      count = profile.unpack1("N", offset: HEADER_SIZE)
      return nil if HEADER_SIZE + 4 + (12 * count) > profile.bytesize

      tag = count.times.lazy.map { profile.unpack("a4NN", offset: HEADER_SIZE + 4 + (12 * _1)) }.find { _1.first == "desc" }
      return nil unless tag

      _signature, offset, size = tag
      return nil if size < 12 || offset + size > profile.bytesize

      description_text(profile.byteslice(offset, size))&.strip&.then { _1 unless _1.empty? }
    end

    def self.description_text(tag)
      case tag.byteslice(0, 4)
      when "desc"
        length = tag.unpack1("N", offset: 8)
        ascii = tag.byteslice(12, length) if 12 + length <= tag.bytesize
        ascii&.delete_suffix("\x00")&.then { _1.ascii_only? ? _1.encode(Encoding::UTF_8) : nil }
      when "mluc"
        return nil if tag.bytesize < 28

        length, start = tag.unpack("NN", offset: 20)
        utf16 = tag.byteslice(start, length) if start + length <= tag.bytesize && length.even?
        utf16 && String.new(utf16, encoding: Encoding::UTF_16BE).encode(Encoding::UTF_8)
      end
    rescue EncodingError
      nil
    end
    private_class_method :description_text

    private

    # ASCII as it reads, which preflight tools compare registered names in; anything else in UTF-16.
    def text(string)
      string.ascii_only? ? PDF::Core::LiteralString.new(string) : string
    end

    def read(profile)
      bytes = case profile
      when String, Pathname then File.binread(profile)
      else
        raise ArgumentError, "output_intent's profile is #{profile.inspect}: give the ICC profile's path or an IO" unless profile.respond_to?(:read)

        profile.read
      end
      raise ArgumentError, "output_intent's profile is empty" if bytes.nil? || bytes.empty?

      bytes.b
    end

    def check_header
      unless @profile.bytesize >= HEADER_SIZE + 4 && @profile.byteslice(36, 4) == "acsp"
        raise ArgumentError, "output_intent's profile is not an ICC profile: its header has no acsp signature"
      end
      declared = @profile.unpack1("N")
      raise ArgumentError, "output_intent's profile is cut short: #{@profile.bytesize} bytes of the #{declared} its header declares" if declared > @profile.bytesize

      space = @profile.byteslice(16, 4)
      raise ArgumentError, "output_intent's profile is for the colour space #{space.inspect}: give a CMYK, RGB or gray one" unless COMPONENTS_BY_COLOR_SPACE.key?(space)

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
  end
end
