# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/pdf_objects"
require_relative "support/cmyk_profile"
require "stringio"
require "tempfile"
require "gamba/prawn"

# Print: the printing condition a document is made for, as an output intent carrying its ICC profile.
class OutputIntentTest < Minitest::Test
  def test_a_profile_file_becomes_the_documents_output_intent
    pdf = with_profile_file(CmykProfile.bytes) do |path|
      Prawn::Document.new(output_intent: path) do
        fill_color 0, 91, 76, 0
        fill_rectangle [0, 700], 100, 100
      end.render
    end
    objects = PdfObjects.new(pdf)
    intents = objects.catalog.fetch("/OutputIntents").map { objects.value(_1) }

    assert_equal 1, intents.size
    intent = intents.first
    assert_equal ["/OutputIntent", "/GTS_PDFX", "u:Gamba test CMYK", "u:Gamba test CMYK"], intent.values_at("/Type", "/S", "/OutputConditionIdentifier", "/Info")
    assert_equal 4, objects.value(intent["/DestOutputProfile"])["/N"]
    assert_equal CmykProfile.bytes, objects.stream(intent["/DestOutputProfile"])
    assert_equal Prawn::Document.new.render[0, 8], pdf[0, 8]
    assert_nil Gamba::PdfCheck.invalidity(pdf)
  end

  def test_a_registered_condition_is_named_with_its_registry
    pdf = Prawn::Document.new(output_intent: {profile: StringIO.new(CmykProfile.bytes), identifier: "FOGRA39", registry: "http://www.color.org",
                                              condition: "Coated FOGRA39 (ISO 12647-2:2004)", info: "Offset, coated paper"}).render
    objects = PdfObjects.new(pdf)
    intent = objects.value(objects.catalog.fetch("/OutputIntents").first)

    assert_equal ["u:FOGRA39", "u:http://www.color.org", "u:Coated FOGRA39 (ISO 12647-2:2004)", "u:Offset, coated paper"],
      intent.values_at("/OutputConditionIdentifier", "/RegistryName", "/OutputCondition", "/Info")
  end

  def test_the_native_api_takes_the_same_option
    document = Gamba.document(output_intent: StringIO.new(Gamba::PdfA::SrgbProfile.bytes))
    document.text "alice"
    objects = PdfObjects.new(document.to_s)
    intent = objects.value(objects.catalog.fetch("/OutputIntents").first)

    assert_equal "u:#{Gamba::PdfA::SrgbProfile::DESCRIPTION}", intent["/OutputConditionIdentifier"]
    assert_equal 3, objects.value(intent["/DestOutputProfile"])["/N"]
  end

  def test_rendering_twice_writes_the_profile_once
    document = Prawn::Document.new(output_intent: StringIO.new(CmykProfile.bytes))
    once = document.render
    twice = document.render

    assert_equal once.bytesize, twice.bytesize
    assert_equal 1, PdfObjects.new(twice).catalog.fetch("/OutputIntents").size
  end

  def test_an_icc_4_profile_names_itself_in_unicode_and_raises_the_pdf_version
    profile = CmykProfile.bytes(description: "Presse coupée", version: 0x04200000)
    pdf = Prawn::Document.new(output_intent: StringIO.new(profile)).render
    objects = PdfObjects.new(pdf)

    assert_equal "u:Presse coupée", objects.value(objects.catalog.fetch("/OutputIntents").first)["/Info"]
    assert_equal "%PDF-1.7", pdf[0, 8]
    assert_equal "%PDF-1.6", Prawn::Document.new(output_intent: StringIO.new(CmykProfile.bytes(version: 0x04100000))).render[0, 8]
  end

  def test_an_icc_2_description_ends_at_its_first_nul
    objects = PdfObjects.new(Prawn::Document.new(output_intent: StringIO.new(CmykProfile.bytes(description: "Press\x00junk"))).render)

    assert_equal "u:Press", objects.value(objects.catalog.fetch("/OutputIntents").first)["/OutputConditionIdentifier"]
  end

  def test_a_description_pointing_past_its_tag_or_the_file_is_left_unread
    profile = CmykProfile.bytes(version: 0x04200000)
    entry = 132 + (12 * profile.unpack1("N", offset: 128).times.find { profile.byteslice(132 + (12 * _1), 4) == "desc" })
    offset = profile.unpack1("N", offset: entry + 4)
    past_the_file = profile.dup.tap do |bytes|
      bytes[entry + 8, 4] = [0x7FFFFFFF].pack("N")
      bytes[offset + 24, 4] = [0x10000000].pack("N")
    end
    past_the_tag = profile.dup.tap { _1[offset + 24, 4] = [0x10000].pack("N") }

    [past_the_file, past_the_tag].each do |bytes|
      objects = PdfObjects.new(Prawn::Document.new(output_intent: StringIO.new(bytes)).render)
      assert_equal "u:Custom", objects.value(objects.catalog.fetch("/OutputIntents").first)["/OutputConditionIdentifier"]
    end
  end

  def test_a_pathname_or_a_file_is_read_as_bytes_whatever_the_default_encodings
    external, internal = Encoding.default_external, Encoding.default_internal
    verbose, $VERBOSE = $VERBOSE, nil
    Encoding.default_external, Encoding.default_internal = Encoding::ISO_8859_1, Encoding::UTF_8
    pdfs = with_profile_file(CmykProfile.bytes) do |path|
      [Prawn::Document.new(output_intent: Pathname.new(path)).render, File.open(path) { Prawn::Document.new(output_intent: _1).render }]
    end
    Encoding.default_external, Encoding.default_internal = external, internal

    pdfs.each do |pdf|
      objects = PdfObjects.new(pdf)
      assert_equal CmykProfile.bytes, objects.stream(objects.value(objects.catalog.fetch("/OutputIntents").first)["/DestOutputProfile"])
    end
  ensure
    Encoding.default_external, Encoding.default_internal = external, internal
    $VERBOSE = verbose
  end

  def test_a_pipe_is_read_as_it_comes
    reader, writer = IO.pipe
    writer.write(CmykProfile.bytes)
    writer.close
    objects = PdfObjects.new(Prawn::Document.new(output_intent: reader).render)

    assert_equal 4, objects.value(objects.value(objects.catalog.fetch("/OutputIntents").first)["/DestOutputProfile"])["/N"]
  ensure
    reader&.close
  end

  def test_an_io_read_before_or_an_attachment_gives_the_whole_profile
    io = StringIO.new(CmykProfile.bytes)
    attachment = Struct.new(:download).new(CmykProfile.bytes)
    [io, io, attachment].each do |profile|
      objects = PdfObjects.new(Prawn::Document.new(output_intent: profile).render)
      assert_equal CmykProfile.bytes, objects.stream(objects.value(objects.catalog.fetch("/OutputIntents").first)["/DestOutputProfile"])
    end
  end

  def test_a_name_ruby_cannot_write_in_unicode_raises_at_once
    ["Presse \xFF", "Presse coupée".b].each do |identifier|
      error = assert_raises(ArgumentError) { Prawn::Document.new(output_intent: {profile: StringIO.new(CmykProfile.bytes), identifier:}) }
      assert_match(/output_intent's identifier/, error.message)
    end
  end

  def test_a_document_without_one_writes_none
    pdf = Prawn::Document.new { text "alice" }.render

    assert_nil PdfObjects.new(pdf).catalog["/OutputIntents"]
  end

  def test_what_cannot_be_an_output_intent_raises
    {
      "x" * 200 => /not an ICC profile/,
      CmykProfile.bytes[0, 300] => /cut short/,
      CmykProfile.bytes(device_class: "scnr") => /class "scnr"/,
      CmykProfile.bytes(color_space: "Lab ") => /space "Lab "/,
      CmykProfile.bytes(version: 0x05000000) => /ICC version 5/,
      CmykProfile.bytes(version: 0x04300000) => /ICC 4.3: PDF 1.7 reads ICC up to 4.2/,
      "" => /empty/
    }.each do |bytes, message|
      error = assert_raises(ArgumentError) { Prawn::Document.new(output_intent: StringIO.new(bytes)) }
      assert_match message, error.message
    end
    profile = -> { StringIO.new(CmykProfile.bytes) }
    assert_match(/not both/, assert_raises(ArgumentError) { Prawn::Document.new(pdf_a: true, output_intent: profile.call) }.message)
    assert_match(/not colour/, assert_raises(ArgumentError) { Prawn::Document.new(output_intent: {profile: profile.call, colour: "FOGRA39"}) }.message)
    assert_match(/needs profile/, assert_raises(ArgumentError) { Prawn::Document.new(output_intent: {identifier: "FOGRA39"}) }.message)
    assert_match(/give a string/, assert_raises(ArgumentError) { Prawn::Document.new(output_intent: {profile: profile.call, identifier: :fogra39}) }.message)
    assert_match(/path or an IO/, assert_raises(ArgumentError) { Prawn::Document.new(output_intent: 39) }.message)
    assert_match(/StringIO.new\(bytes\)/, assert_raises(ArgumentError) { Prawn::Document.new(output_intent: CmykProfile.bytes) }.message)
    assert_match(/missing.icc not found/, assert_raises(ArgumentError) { Prawn::Document.new(output_intent: Pathname.new("missing.icc")) }.message)
    assert_raises(ArgumentError) { Gamba.document(output_intents: profile.call) }
  end

  private

  def with_profile_file(bytes)
    Tempfile.create(["press", ".icc"], binmode: true) do |file|
      file.write(bytes)
      file.close
      yield file.path
    end
  end
end
