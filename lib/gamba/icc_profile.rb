# frozen_string_literal: true

module Gamba
  # An ICC profile embedded in an image (a JPEG's APP2 segments, a PNG's iCCP chunk), checked as far as a PDF reader
  # relies on it before it is written as the image's ICCBased colour space (ISO 32000-1 §8.6.5.5). An image's
  # profile comes with the image, from wherever the image came from: one that does not pass raises Invalid, which
  # the image catches to fall back on device colour, as browsers do with a profile they cannot read.
  class IccProfile
    Invalid = Class.new(ArgumentError)

    HEADER_BYTES = OutputIntent::HEADER_BYTES
    TAG_ENTRY_BYTES = 12
    COMPONENTS_BY_COLOR_SPACE = OutputIntent::COMPONENTS_BY_COLOR_SPACE
    # Input, display, output and colour space conversion profiles: the classes ICCBased takes.
    DEVICE_CLASSES = %w[scnr mntr prtr spac].freeze
    CONNECTION_SPACES = ["XYZ ", "Lab "].freeze
    # What converts a profile's colours (ICC.1:2010 §8): a lookup table, AToB0, for any colour space, or the gray
    # tone curve, or RGB's matrix and curves.
    MATRIX_TAGS_BY_COMPONENTS = {1 => %w[kTRC], 3 => %w[rXYZ gXYZ bXYZ rTRC gTRC bTRC]}.freeze
    # The PDF version that reads each version of ICC (ISO 32000-1 Table 67): 2.0 and 2.1 from PDF 1.3, 2.2 and
    # later from 1.4, 4.0 to 4.2 as OutputIntent says. ICC 4.3 and later need PDF 2.0, which Gamba does not write.
    PDF_VERSION_BY_ICC_2_MINOR = {0 => 1.3, 1 => 1.3}.freeze

    attr_reader :bytes, :components, :pdf_version

    # The profile's bytes, cut to the size its header declares: JPEG segments and PNG chunks may pad it.
    def initialize(bytes)
      raise Invalid, "has no acsp signature" unless bytes.bytesize >= HEADER_BYTES + 4 && bytes.byteslice(36, 4) == "acsp"

      size = bytes.unpack1("N")
      raise Invalid, "is cut short: #{bytes.bytesize} bytes of the #{size} its header declares" if size > bytes.bytesize
      raise Invalid, "declares #{size} bytes, less than its header" if size < HEADER_BYTES + 4

      @bytes = bytes.byteslice(0, size).b
      @components = COMPONENTS_BY_COLOR_SPACE.fetch(@bytes.byteslice(16, 4)) { raise Invalid, "is for the colour space #{@bytes.byteslice(16, 4).inspect}" }
      raise Invalid, "is of the class #{@bytes.byteslice(12, 4).inspect}" unless DEVICE_CLASSES.include?(@bytes.byteslice(12, 4))
      raise Invalid, "connects through #{@bytes.byteslice(20, 4).inspect}" unless CONNECTION_SPACES.include?(@bytes.byteslice(20, 4))

      @pdf_version = pdf_version_for(@bytes.getbyte(8), @bytes.getbyte(9) >> 4)
      check_tags
    end

    private

    def pdf_version_for(major, minor)
      case major
      when 2 then PDF_VERSION_BY_ICC_2_MINOR.fetch(minor, 1.4)
      when 4 then OutputIntent::PDF_VERSION_BY_ICC_4_MINOR.fetch(minor) { raise Invalid, "is ICC 4.#{minor}" }
      else raise Invalid, "is ICC version #{major}"
      end
    end

    # Every tag lies after the tag table and within the profile, as a reader follows their offsets, and the tags
    # that convert its colours are there.
    def check_tags
      size = @bytes.bytesize
      count = @bytes.unpack1("N", offset: HEADER_BYTES)
      table_end = HEADER_BYTES + 4 + (count * TAG_ENTRY_BYTES)
      raise Invalid, "lists #{count} tags, more than it holds" if table_end > size

      signatures = Array.new(count) do |index|
        signature, offset, length = @bytes.unpack("a4NN", offset: HEADER_BYTES + 4 + (index * TAG_ENTRY_BYTES))
        raise Invalid, "has a tag outside its data" if offset < table_end || offset + length > size

        signature
      end
      matrix_tags = MATRIX_TAGS_BY_COMPONENTS[@components]
      return if signatures.include?("A2B0") || (matrix_tags && (matrix_tags - signatures).empty?)

      raise Invalid, "has no tag converting its colours"
    end
  end
end
