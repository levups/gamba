# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/pdf_objects"
require_relative "support/cmyk_profile"
require "stringio"
require "zlib"
require "gamba/prawn"

# Images that carry an ICC profile, a JPEG's APP2 segments or a PNG's iCCP chunk, keep it as their ICCBased colour
# space with image_profiles: true, and by default in Gamba's own API.
class ImageProfileTest < Minitest::Test
  FIXTURES = File.join(__dir__, "fixtures/images")
  SRGB = Gamba::PdfA::SrgbProfile.bytes
  INVERTED_CMYK_DECODE = [1, 0, 1, 0, 1, 0, 1, 0].freeze

  def test_the_prawn_api_paints_profiled_images_in_device_colour_unless_told
    images = [jpeg("cmyk.jpg", CmykProfile.bytes), jpeg("rgb.jpg", SRGB), png(profile: SRGB)]
    draw = ->(**options) { Prawn::Document.new(**options) { images.each { image StringIO.new(_1), width: 20 } }.render }
    pdf = draw.call

    assert_equal pdf, draw.call(image_profiles: false)
    assert_equal %w[/DeviceCMYK /DeviceRGB /DeviceRGB], color_spaces(pdf)
  end

  def test_a_cmyk_jpeg_keeps_its_profile_split_over_segments_in_any_order
    profile = CmykProfile.bytes
    pdf = render(jpeg("cmyk.jpg", profile, segment_bytes: 500, order: :reverse))
    objects = PdfObjects.new(pdf)
    image = images(objects).first
    space = image.fetch("/ColorSpace")

    assert_equal "/ICCBased", space.first
    assert_equal 4, objects.value(space.last)["/N"]
    assert_equal profile, objects.stream(space.last)
    assert_equal INVERTED_CMYK_DECODE, image["/Decode"]
    assert_nil Gamba::PdfCheck.invalidity(pdf)
  end

  def test_rgb_and_gray_jpegs_and_pngs_keep_their_profiles
    pdf = render(jpeg("rgb.jpg", SRGB), jpeg("gray.jpg", gray_profile), png(profile: SRGB), png(profile: gray_profile, color_type: 0))
    objects = PdfObjects.new(pdf)

    assert_equal [3, 1, 3, 1], images(objects).map { objects.value(_1["/ColorSpace"].last)["/N"] }
    assert_nil Gamba::PdfCheck.invalidity(pdf)
  end

  def test_images_sharing_a_profile_embed_it_once
    pdf = render(jpeg("rgb.jpg", SRGB), png(profile: SRGB), png(profile: SRGB, color_type: 6), png(profile: SRGB, palette: true))
    objects = PdfObjects.new(pdf)
    spaces = images(objects).map { _1["/ColorSpace"] }
    profiles = spaces.map { (_1.first == "/Indexed") ? _1[1].last : _1.last }

    assert_equal 1, profiles.uniq.size
    assert_equal SRGB, objects.stream(profiles.first)
    assert_equal "/Indexed", spaces.last.first
    assert_equal "/DeviceGray", objects.value(images(objects)[2]["/SMask"])["/ColorSpace"]
  end

  def test_an_image_carrying_the_output_intents_profile_shares_its_stream
    profile = CmykProfile.bytes
    cmyk = jpeg("cmyk.jpg", profile)
    pdf = Prawn::Document.new(output_intent: StringIO.new(profile), image_profiles: true) { image StringIO.new(cmyk), width: 20 }.render
    objects = PdfObjects.new(pdf)
    intent = objects.value(objects.catalog.fetch("/OutputIntents").first)

    assert_equal intent["/DestOutputProfile"], images(objects).first["/ColorSpace"].last
    assert_equal 1, pdf.scan("<</N 4\n").size, "one profile stream"
  end

  def test_an_icc_4_profile_raises_the_pdf_version_it_needs
    assert_equal "%PDF-1.5", render(jpeg("cmyk.jpg", CmykProfile.bytes))[0, 8]
    assert_equal "%PDF-1.7", render(jpeg("cmyk.jpg", CmykProfile.bytes(version: 0x04200000)))[0, 8]
  end

  # Ignored, as browsers ignore a profile they cannot read: the image is drawn as Prawn draws it.
  def test_a_profile_that_cannot_be_used_leaves_the_image_in_device_colour
    profile = CmykProfile.bytes
    segments = ->(numbers, count) { numbers.map { app2(profile.byteslice((_1 - 1) * 400, 400), _1, count) }.join }
    beyond = profile.dup.tap { _1[128 + 4 + 4, 4] = [profile.bytesize].pack("N") }
    {
      "a missing segment" => splice("cmyk.jpg", segments.call([1, 3], 3)),
      "a repeated segment" => splice("cmyk.jpg", segments.call([1, 1, 2], 3)),
      "counts that differ" => splice("cmyk.jpg", segments.call([1], 2) + app2(profile.byteslice(400..), 2, 3)),
      "segment number 0" => splice("cmyk.jpg", app2(profile, 0, 1)),
      "an RGB profile in a CMYK JPEG" => jpeg("cmyk.jpg", SRGB),
      "no acsp signature" => jpeg("cmyk.jpg", profile.dup.tap { _1[36, 4] = "xxxx" }),
      "a cut profile" => jpeg("cmyk.jpg", profile.byteslice(0, 600)),
      "a tag beyond the end" => jpeg("cmyk.jpg", beyond),
      "too many tags" => jpeg("cmyk.jpg", profile.dup.tap { _1[128, 4] = [0xFFFFFFFF].pack("N") }),
      "no tags" => jpeg("cmyk.jpg", [132].pack("N") + profile.byteslice(4, 124) + [0].pack("N")),
      "a tag inside the header" => jpeg("cmyk.jpg", profile.dup.tap { _1[128 + 4 + 4, 4] = [0].pack("N") }),
      "no A2B0 tag" => jpeg("cmyk.jpg", profile.sub("A2B0", "XXXX")),
      "an RGB profile with no matrix" => png(profile: SRGB.sub("rXYZ", "XXXX")),
      "a gray profile with no tone curve" => jpeg("gray.jpg", gray_profile.sub("kTRC", "XXXX")),
      "ICC 4.3, which needs PDF 2.0" => jpeg("cmyk.jpg", CmykProfile.bytes(version: 0x04300000)),
      "ICC 5" => jpeg("cmyk.jpg", CmykProfile.bytes(version: 0x05000000)),
      "an abstract profile" => jpeg("cmyk.jpg", CmykProfile.bytes(device_class: "abst")),
      "a Lab profile" => jpeg("cmyk.jpg", CmykProfile.bytes(color_space: "Lab ")),
      "an iCCP chunk that does not inflate" => png(icc_chunk: "sRGB\x00\x00not zlib".b),
      "an iCCP chunk with no name" => png(icc_chunk: "\x00\x00".b + Zlib::Deflate.deflate(SRGB)),
      "an iCCP chunk of method 1" => png(icc_chunk: "sRGB\x00\x01".b + Zlib::Deflate.deflate(SRGB)),
      "an iCCP chunk inflating to 17 MB" => png(icc_chunk: "sRGB\x00\x00".b + Zlib::Deflate.deflate(SRGB + ("\x00" * (17 << 20)), Zlib::BEST_COMPRESSION))
    }.each do |what, data|
      pdf = render(data)

      assert_match %r{\A/Device}, color_spaces(pdf).first.to_s, what
    end
  end

  def test_gamba_document_keeps_profiles_unless_told
    kept = Gamba.document.tap { _1.image(StringIO.new(jpeg("rgb.jpg", SRGB)), width: 20) }.to_s
    device = Gamba.document(image_profiles: false).tap { _1.image(StringIO.new(jpeg("rgb.jpg", SRGB)), width: 20) }.to_s

    assert_equal ["/ICCBased"], color_spaces(kept).map(&:first)
    assert_equal ["/DeviceRGB"], color_spaces(device)
  end

  def test_pdf_a_takes_a_cmyk_jpeg_that_keeps_its_profile
    cmyk = jpeg("cmyk.jpg", CmykProfile.bytes)
    rgb = jpeg("rgb.jpg", SRGB)
    error = assert_raises(Prawn::Errors::PdfAViolation) { Prawn::Document.new(pdf_a: true) { image StringIO.new(cmyk) } }
    assert_match(/image_profiles: true/, error.message)

    pdf = Prawn::Document.new(pdf_a: true, image_profiles: true) do
      image StringIO.new(cmyk), width: 20
      image StringIO.new(rgb), width: 20
    end.render

    assert_equal %w[/ICCBased /ICCBased], color_spaces(pdf).map(&:first)
    require_verapdf
    assert_nil Gamba::PdfCheck.pdf_a_failure(pdf)
  end

  private

  def render(*images)
    Prawn::Document.new(image_profiles: true) { images.each { image StringIO.new(_1), width: 20 } }.render
  end

  # The images placed, in the order they were, without their soft masks.
  def images(objects)
    all = objects.of_type("/XObject").select { _1["/Subtype"] == "/Image" }
    masks = all.filter_map { _1["/SMask"] }.map { objects.value(_1) }
    all - masks
  end

  def color_spaces(pdf)
    images(PdfObjects.new(pdf)).map { _1["/ColorSpace"] }
  end

  # A fixture JPEG with the profile in APP2 segments of at most segment_bytes, placed after its start of image.
  def jpeg(name, profile, segment_bytes: 65_519, order: :forward)
    pieces = profile.b.scan(/.{1,#{segment_bytes}}/mn)
    segments = pieces.each_with_index.map { |piece, index| app2(piece, index + 1, pieces.size) }
    splice(name, (order == :reverse) ? segments.reverse.join : segments.join)
  end

  def splice(name, segments)
    data = File.binread(File.join(FIXTURES, name))
    data.byteslice(0, 2) + segments + data.byteslice(2..)
  end

  def app2(piece, number, count)
    body = "ICC_PROFILE\x00".b + [number, count].pack("CC") + piece.to_s.b
    [0xFF, 0xE2, body.bytesize + 2].pack("CCn") + body
  end

  # A 2x2 PNG: gray (0), RGB (2), RGB with alpha (6), or indexed when palette, with an iCCP chunk.
  def png(profile: nil, color_type: 2, palette: false, icc_chunk: nil)
    color_type = 3 if palette
    samples = {0 => 1, 2 => 3, 3 => 1, 6 => 4}.fetch(color_type)
    rows = Array.new(2) { "\x00".b + ("\x7F".b * samples * 2) }.join
    icc_chunk ||= "ICC Profile\x00\x00".b + Zlib::Deflate.deflate(profile) if profile
    "\x89PNG\r\n\x1A\n".b + chunk("IHDR", [2, 2, 8, color_type, 0, 0, 0].pack("NNCCCCC")) +
      (icc_chunk ? chunk("iCCP", icc_chunk) : "".b) + (palette ? chunk("PLTE", "\x00\x00\x00\x7F\x7F\x7F".b) : "".b) +
      chunk("IDAT", Zlib::Deflate.deflate(rows)) + chunk("IEND", "")
  end

  def chunk(type, data)
    [data.bytesize].pack("N") + type.b + data.b + [Zlib.crc32(type + data.b)].pack("N")
  end

  # A gray display profile: its white point and an identity tone curve.
  def gray_profile
    @gray_profile ||= begin
      tags = [["wtpt", CmykProfile::SRGB.xyz(CmykProfile::D50_WHITE)],
        ["kTRC", "curv".b + ("\x00" * 4) + [0].pack("N")], ["desc", CmykProfile::SRGB.text_description("Gamba test gray")]]
      directory = [tags.size].pack("N")
      data = +"".b
      tags.each do |signature, tag|
        directory << [signature, 128 + 4 + (tags.size * 12) + data.bytesize, tag.bytesize].pack("a4N2")
        data << tag << ("\x00" * ((4 - (tag.bytesize % 4)) % 4))
      end
      body = directory + data
      header = [128 + body.bytesize, "", 0x02100000, "mntr", "GRAY", "XYZ ", 2026, 1, 1, 0, 0, 0, "acsp", "", 0, "", "", 0, 0,
        *CmykProfile::D50_WHITE.map { CmykProfile::SRGB.s15_fixed16(_1) }, ""].pack("N a4 N a4 a4 a4 n6 a4 a4 N a4 a4 Q> N N3 a4") + ("\x00" * 44)
      header + body
    end
  end
end
