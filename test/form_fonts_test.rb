# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "open3"
require "gamba/prawn"
require_relative "support/pdf_objects"
require_relative "support/cmyk_profile"
require_relative "../bench/native_bench"

# Form fields drawn in an embedded font: the font: option, the current font of tagged and PDF/A documents, and
# Gamba.fill's font:, checked by veraPDF and read back by qpdf and Poppler.
class FormFontsTest < Minitest::Test
  def test_a_pdf_ua_form_draws_values_and_list_boxes_in_its_embedded_font
    pdf = order_form(pdf: :ua, lang: "en", info: {Title: "Order"}).to_s
    fields = acro_form_fields(pdf).to_h { [_1["fullname"], _1] }

    assert_match %r{\A/F\d+\.WinAnsi 10\.0 Tf 0 g\z}, default_appearances(pdf).fetch("name")
    assert_equal "u:Ελένη Martin", fields.fetch("name")["value"]
    refute_includes pdf, "/BaseFont /Helvetica"
    assert_includes output("pdftotext", write(pdf), "-"), "Ελένη Martin"
    assert_valid pdf, "ua1"
  end

  def test_pdf_a_documents_take_form_fields_drawn_in_their_font
    pdf = order_form(pdf_a: :a, lang: "en", info: {Title: "Order"}).to_s

    assert_equal %w[agree city code country name notes size], acro_form_fields(pdf).map { _1["fullname"] }.uniq.sort
    assert_valid pdf, "3a"
    assert_valid order_form(pdf_a: true).to_s, "3b"
  end

  def test_fill_in_an_embedded_font_names_it_in_linear_time_past_a_form_naming_thousands_of_fonts
    font = dejavu_file
    form = Prawn::Document.new do
      text_field "name", at: [0, 700], width: 100, height: 20
      fonts = send(:acro_form)[:DR][:Font]
      (1..20_000).each { fonts[:"F#{_1}.0"] = fonts[:Helv] }
    end.render
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    filled = Gamba.fill(form, {"name" => "Alice"}, font:)

    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
    assert_match(%r{\A/F20001\.WinAnsi }, default_appearances(filled).fetch("name"))
  end

  def test_fill_in_an_embedded_font_keeps_the_forms_own_default_appearance_and_turns_tabs_into_spaces
    font = dejavu_file
    form = Prawn::Document.new do
      text_field("name", at: [0, 700], width: 100, height: 20).data.delete(:DA)
      text_field "notes", at: [0, 650], width: 100, height: 40, multiline: true
      send(:acro_form)[:DA] = PDF::Core::LiteralString.new("/Helv 0 Tf 0 0 1 rg")
    end.render
    filled = Gamba.fill(form, {"name" => "one\ttwo", "notes" => "three\tfour"}, font:)

    assert_match(%r{\A/F1\.WinAnsi 0 Tf 0 0 1 rg\z}, default_appearances(filled).fetch("name"))
    assert_equal ["one two"], output("qpdf", "--qdf", "--object-streams=disable", write(filled), "-").b.scan(/^\((one.*?)\) Tj$/).flatten
    drawn = Prawn::Document.new { text_field "notes", at: [0, 700], width: 100, height: 40, value: "one\ttwo", multiline: true, font: }.render
    assert_includes output("pdftotext", write(drawn), "-"), "one two"
  end

  def test_fill_in_an_embedded_font_keeps_the_size_and_colour_readers_type_in
    font = dejavu_file
    appearances = {"auto" => "/Helv 0 Tf 0 0 1 rg", "sized" => "0.5 g /Helv 12 Tf", "none" => "0 g"}
    form = Prawn::Document.new do
      appearances.each_with_index do |(name, appearance), index|
        text_field(name, at: [0, 700 - (30 * index)], width: 100, height: 20).data[:DA] = PDF::Core::LiteralString.new(appearance)
      end
    end.render
    filled = default_appearances(Gamba.fill(form, appearances.keys.to_h { [_1, "Alice"] }, font:))

    assert_match(%r{\A/F1\.WinAnsi 0 Tf 0 0 1 rg\z}, filled.fetch("auto"))
    assert_match(%r{\A0\.5 g /F1\.WinAnsi 12 Tf\z}, filled.fetch("sized"))
    assert_match(%r{\A/F1\.WinAnsi 10\.0 Tf 0 g\z}, filled.fetch("none"))

    inherited = Prawn::Document.new do
      widget = text_field("x", at: [0, 700], width: 100, height: 20)
      parent = ref!({T: PDF::Core::LiteralString.new("parent"), FT: :Tx, DA: ref!(PDF::Core::LiteralString.new("/Helv 14 Tf 1 0 0 rg")), Kids: [widget]})
      %i[T FT DA].each { widget.data.delete(_1) }
      widget.data[:Parent] = parent
      acro_form[:Fields] = [parent]
    end.render
    widget = PdfObjects.new(Gamba.fill(inherited, {"parent" => "Alice"}, font:)).of_type("/Annot").first

    assert_match(%r{\A/F1\.WinAnsi 14 Tf 1 0 0 rg\z}, widget["/DA"].delete_prefix("u:"))
  end

  def test_a_line_break_in_one_line_of_an_embedded_font_shows_as_a_space
    document = Prawn::Document.new
    document.text_field "name", at: [0, 700], width: 200, height: 20, value: "Alice\nMartin", font: dejavu_file
    blank = Prawn::Document.new.tap { _1.text_field "name", at: [0, 700], width: 200, height: 20 }.render
    filled = Gamba.fill(blank, {"name" => "Alice\nMartin"}, font: dejavu_file)

    [document.render, filled].each do |pdf|
      shown = output("qpdf", "--qdf", "--object-streams=disable", write(pdf), "-").b.scan(/^\((.*?)\) Tj$/m).flatten

      assert_equal ["Alice Martin"], shown
    end
  end

  def test_font_names_the_font_of_a_field_in_any_document
    document = Prawn::Document.new
    document.font_families["DejaVu"] = {normal: dejavu_file}
    document.text_field "name", at: [0, 700], width: 200, height: 20, value: "Ελένη", font: "DejaVu"
    document.choice_field "city", at: [0, 650], width: 200, height: 40, options: %w[Paris Zürich], value: "Zürich", list: true, font: dejavu_file
    pdf = document.render
    resources = PdfObjects.new(pdf).then { |objects| objects.value(objects.catalog["/AcroForm"])["/DR"] }

    assert_includes output("pdftotext", write(pdf), "-"), "Ελένη"
    assert(default_appearances(pdf).values.all? { _1.match?(%r{\A/F\d+\.WinAnsi 10\.0 Tf 0 g\z}) })
    assert resources["/Font"].keys.any? { _1.start_with?("/F") }
    assert_raises_with(ArgumentError, /Helvetica or in an embedded font/) { document.text_field "other", at: [0, 600], width: 100, height: 20, font: "Courier" }
    assert_raises_with(Prawn::Errors::IncompatibleStringEncoding, /no glyph/) { document.text_field "other", at: [0, 600], width: 100, height: 20, value: "\u{10FFFD}", font: "DejaVu" }
    assert_equal 2, document.page.dictionary.data[:Annots].size, "a field that raises leaves no widget"
  end

  def test_a_field_that_raises_adds_no_font_to_the_form
    document = Prawn::Document.new
    document.check_box "agree", at: [0, 700]
    raised = assert_raises(Prawn::Errors::IncompatibleStringEncoding) { document.text_field "name", at: [0, 600], width: 100, height: 20, value: "a\u{10FFFD}", font: dejavu_file }

    assert_match(/\Athe field's font \(DejaVuSans\) has no glyph for ".+", in ".+"\z/, raised.message)
    assert_equal %i[Helv ZaDb], document.send(:acro_form)[:DR][:Font].keys
    assert_raises(ArgumentError) { document.text_field "", at: [0, 600], width: 100, height: 20, font: dejavu_file }
    refute_includes document.render, "/FontFile2", "nor a font to type in"
  end

  def test_pdf_a_and_pdf_ua_refuse_a_text_field_left_in_helvetica_even_empty
    assert_raises_with(Prawn::Errors::PdfAViolation, /Helvetica/) { Prawn::Document.new(pdf_a: true).text_field "name", at: [0, 700], width: 100, height: 20 }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /Helvetica/) do
      Gamba.document(pdf: :ua, lang: "en", info: {Title: "Order"}).choice_field "city", options: %w[Paris], tooltip: "City"
    end
    Prawn::Document.new(pdf_a: true).check_box "agree", at: [0, 700]
  end

  def test_native_fields_take_a_font_too_and_both_viewers_draw_it
    document = Gamba.document(margin: 36)
    document.register_font "DejaVu", normal: dejavu_file
    document.text_field "name", value: "Ελένη Martin", font: "DejaVu"
    document.choice_field "city", options: %w[Paris Zürich], value: "Zürich", list: true, font: "DejaVu"
    path = write(document.to_s)

    assert(default_appearances(document.to_s).values.all? { _1.start_with?("/F") })
    ["Ελένη Martin", "Zürich"].each do |text|
      assert_includes output("pdftotext", path, "-"), text
      assert_includes output("mutool", "draw", "-F", "txt", path), text
    end
  end

  def test_an_untagged_document_keeps_helvetica_unless_told
    document = Prawn::Document.new
    document.font dejavu_file
    document.text_field "name", at: [0, 700], width: 200, height: 20, value: "Alice"

    assert_equal({"name" => "/Helv 10.0 Tf 0 g"}, default_appearances(document.render))
  end

  def test_text_typed_into_a_blank_field_draws_in_the_fields_font
    font = dejavu_file
    prawn = Prawn::Document.new { text_field "name", at: [0, 700], width: 200, height: 20, font: }.render
    blank = order_form(pdf: :ua, lang: "en", info: {Title: "Order"}, values: false).to_s

    [prawn, blank].each do |pdf|
      path = write(typed(pdf, "name", TYPED))
      assert_includes output("pdftotext", path, "-"), TYPED
      assert_includes output("mutool", "draw", "-F", "txt", path), TYPED
    end
    assert_valid blank, "ua1"
    assert_valid order_form(pdf_a: true, values: false).to_s, "3b"
  end

  def test_text_typed_into_a_filled_field_draws_in_the_font_it_was_filled_in
    form = Prawn::Document.new { text_field "name", at: [0, 700], width: 200, height: 20 }.render
    filled = Gamba.fill(form, {"name" => "Alice"}, font: dejavu_file)

    assert_includes output("pdftotext", write(typed(filled, "name", TYPED, was: "Alice")), "-"), TYPED
  end

  def test_a_form_filled_again_keeps_one_font_to_type_in
    font = dejavu_file
    form = Prawn::Document.new { text_field "name", at: [0, 700], width: 200, height: 20 }.render
    twice = Gamba.fill(Gamba.fill(form, {"name" => "Alice"}, font:), {"name" => "Bob"}, font:)

    assert_equal 1, typing_fonts(twice).size
    assert_includes output("pdftotext", write(typed(twice, "name", TYPED, was: "Bob")), "-"), TYPED

    tabbed = Prawn::Document.new { text_field("name", at: [0, 700], width: 200, height: 20).data[:DA] = PDF::Core::LiteralString.new("/Helv\t0 Tf 0 g") }.render
    filled = Gamba.fill(tabbed, {"name" => "Alice"}, font:)
    named = default_appearances(filled).fetch("name")[%r{\A/(\S+)\t}, 1]
    objects = PdfObjects.new(filled)
    assert_includes objects.value(objects.value(objects.catalog["/AcroForm"])["/DR"])["/Font"].keys, "/#{named}"
  end

  def test_a_document_rendered_twice_writes_its_font_to_type_in_once
    document = Prawn::Document.new
    document.text_field "name", at: [0, 700], width: 200, height: 20, font: dejavu_file
    document.render

    assert_equal 1, typing_fonts(document.render).size
  end

  # A glyph whose outline does not read is left out of the font readers type in, rather than fail the form.
  def test_a_malformed_glyph_is_left_out_of_the_font_to_type_in
    bytes = File.binread(dejavu_file)
    dejavu = Gamba::TrueType::File.new(bytes)
    outline = dejavu.glyph_data(dejavu.glyph_by_code["þ".ord])
    at = bytes.index(outline)
    bytes[at, 2] = [0x7FFF].pack("n")
    path = File.join(Dir.mktmpdir, "Broken.ttf")
    File.binwrite(path, bytes)
    pdf = Prawn::Document.new { text_field "name", at: [0, 700], width: 200, height: 20, value: "Alice", font: path }.render
    widths = PdfObjects.new(pdf).value(typing_fonts(pdf).first["/Widths"])

    assert_equal 0, widths[0xFE - 32], "no þ"
    assert widths[0xFC - 32].positive?, "ü"
  end

  # Horizontal metrics cut short: the glyphs past them have no side bearing to read.
  def test_glyphs_past_short_horizontal_metrics_are_left_out_of_the_font_to_type_in
    bytes = File.binread(dejavu_file)
    entries = Array.new(bytes.unpack1("@4 n")) { |index| bytes.unpack("@#{12 + (16 * index)} a4 N3") }
    hhea = entries.find { _1[0] == "hhea" }[2]
    hmtx_index = entries.index { _1[0] == "hmtx" }
    bytes[hhea + 34, 2] = [3].pack("n")
    bytes[12 + (16 * hmtx_index) + 12, 4] = [12].pack("N")
    path = File.join(Dir.mktmpdir, "Short.ttf")
    File.binwrite(path, bytes)

    assert_equal 1, typing_fonts(Prawn::Document.new { text_field "name", at: [0, 700], width: 200, height: 20, font: path }.render).size
  end

  # One font per document, whatever the number of fields: WinAnsiEncoding's characters, each with its glyph and its
  # width, in a font program whose Unicode cmap finds them.
  def test_the_font_readers_type_in_holds_every_character_of_win_ansi_encoding_once_per_document
    font = dejavu_file
    pdf = Prawn::Document.new do
      text_field "name", at: [0, 700], width: 200, height: 20, font:, value: "Ελένη"
      choice_field "city", at: [0, 650], width: 200, height: 20, options: %w[Paris Zürich], value: "Paris", font:
    end.render
    objects = PdfObjects.new(pdf)
    fonts = objects.value(objects.value(objects.catalog["/AcroForm"])["/DR"])["/Font"]
    names = default_appearances(pdf).values.map { _1[%r{\A/(\S+)}, 1] }.uniq
    name, = names
    typing = objects.value(fonts.fetch("/#{name}"))
    program = Gamba::TrueType::File.new(objects.stream(objects.value(typing["/FontDescriptor"])["/FontFile2"]))
    widths = objects.value(typing["/Widths"])
    dejavu = Gamba::TrueType::File.open(font)

    assert_equal [name], names
    assert_equal [name], fonts.keys.map { _1.delete_prefix("/") }.grep(/WinAnsi/)
    assert_equal ["/TrueType", "/WinAnsiEncoding", 32, 255], typing.values_at("/Subtype", "/Encoding", "/FirstChar", "/LastChar")
    assert_equal 0, objects.value(typing["/FontDescriptor"])["/Flags"] & 4, "not symbolic"
    (32..255).each do |code|
      character = code.chr(Encoding::Windows_1252).encode(Encoding::UTF_8).ord
      next if [127, 160, 173].include?(code)

      assert program.glyph_by_code[character].positive?, "a glyph for #{character.chr(Encoding::UTF_8)}"
      assert_equal Integer(dejavu.advance_widths[dejavu.glyph_by_code[character]] * 1000.0 / dejavu.header.units_per_em), widths[code - 32]
    rescue Encoding::UndefinedConversionError
      assert_equal 0, widths[code - 32]
    end
  end

  def test_an_opentype_field_font_names_its_own_font_for_typing
    font = File.join(NativeBench::DATA_DIRECTORY, "fonts", "Bodoni-Book.otf")
    pdf = Prawn::Document.new { text_field "name", at: [0, 700], width: 200, height: 20, value: "Alice", font: }.render

    assert_match %r{\A/F\d+\.0 10\.0 Tf 0 g\z}, default_appearances(pdf).fetch("name")
  end

  def test_fill_draws_values_in_an_embedded_font_and_keeps_a_pdf_ua_form_valid
    blank = order_form(pdf: :ua, lang: "en", info: {Title: "Order"}, values: false).to_s
    filled = Gamba.fill(blank, {"name" => "Ελένη Martin", "notes" => "Two lines\nof notes", "agree" => true, "city" => "Zürich"}, font: dejavu_file)
    fields = acro_form_fields(filled).to_h { [_1["fullname"], _1] }

    assert_equal "u:Ελένη Martin", fields.fetch("name")["value"]
    assert_match %r{\A/F\d+\.WinAnsi 10\.0 Tf 0 g\z}, default_appearances(filled).fetch("notes")
    assert_includes output("pdftotext", write(filled), "-"), "Ελένη Martin"
    assert_valid filled, "ua1"
    refute Gamba::PdfCheck.pdf_a_failure(Gamba.fill(blank, "name" => "Alice"), flavour: "ua1").nil?, "a fill in Helvetica is not PDF/UA"
    assert_raises_with(ArgumentError, /TrueType or OpenType/) { Gamba.fill(blank, {"name" => "Alice"}, font: "Courier") }
  end

  def test_a_filled_form_keeps_its_source_claims_only_where_they_stay_true
    blank = order_form(pdf_a: true, lang: "en", info: {Title: "Order", Author: "Alice"}, values: false).to_s
    filled = Gamba.fill(blank, {"name" => "Ελένη"}, font: dejavu_file)
    objects = PdfObjects.new(filled)

    assert_equal ["Order", "Alice"], objects.info.values_at("/Title", "/Author").map { _1.delete_prefix("u:") }
    assert_includes filled.b, "<pdfaid:part>3</pdfaid:part>", "the metadata stream stays unfiltered"

    part_one = blank.b.sub("<pdfaid:part>3</pdfaid:part>", "<pdfaid:part>1</pdfaid:part>")
    invoice = order_form(pdf_a: true, lang: "en", info: {Title: "Order"}, values: false).tap { _1.factur_x("<rsm:CrossIndustryInvoice/>") }.to_s
    [part_one, invoice].each do |source|
      catalog = PdfObjects.new(Gamba.fill(source, {"name" => "Ελένη"}, font: dejavu_file)).catalog

      refute catalog.key?("/Metadata")
      refute catalog.key?("/OutputIntents")
    end

    rdf = ->(body) { %(<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="">#{body}</rdf:Description></rdf:RDF>) }
    part = ->(prefix, number, ua = 1) { rdf.call(%(<#{prefix}:part xmlns:#{prefix}="http://www.aiim.org/pdfa/ns/id/">#{number}</#{prefix}:part><pdfuaid:part xmlns:pdfuaid="http://www.aiim.org/pdfua/ns/id/">#{ua}</pdfuaid:part>)) }
    ua_only = ->(body) { rdf.call(body) }
    srgb = Gamba::PdfA::SrgbProfile.bytes
    {
      [part.call("a", 3)] => true, [part.call("a", 2)] => true, [part.call("a", 1)] => false, [part.call("a", 4)] => false,
      ["#{part.call("pdfaid", 1)}#{" " * 70_000}"] => false, [part.call("pdfaid", 3), :ASCIIHexDecode] => false,
      [part.call("a", 3), nil, CmykProfile.bytes] => false, [part.call("a", 3), nil, :none] => false, [part.call("a", 3, 2)] => false,
      [ua_only.call(%(<pdfuaid:part xmlns:pdfuaid="http://www.aiim.org/pdfua/ns/id/">1</pdfuaid:part>)), nil, :none] => true,
      [ua_only.call(%(<part xmlns="http://www.aiim.org/pdfua/ns/id/">2</part>)), nil, :none] => false,
      [ua_only.call(%(<u:part xmlns:u="http://www.aiim.org/pdfua/ns/id/" rdf:datatype="http://www.w3.org/2001/XMLSchema#integer">2</u:part>)), nil, :none] => false,
      [ua_only.call(%(<u:part xmlns:u="http://www.aiim.org/pdfua/ns/id/"><rdf:value>1</rdf:value></u:part>)), nil, :none] => false,
      [rdf.call(%(<a:part xmlns:a="http&#58;//www.aiim.org/pdfa/ns/id/">1</a:part>))] => false,
      [rdf.call(%(<a:part xmlns:a="http://www.aiim.org/pdfa/ns/id/">3</a:part><x:GTS_PDFXVersion xmlns:x="http://www.npes.org/pdfx/ns/id/">PDF/X-4</x:GTS_PDFXVersion>))] => false,
      [rdf.call(%(<r xmlns:a="http://www.aiim.org/pdfa/ns/id/">#{"<a:part>3</a:part>" * 2000}</r>))] => true
    }.each do |(xml, filter, profile), kept|
      metadata = filter ? "#{xml.unpack1("H*")}>" : xml
      profile ||= srgb
      source = Prawn::Document.new do
        text_field "name", at: [0, 700], width: 100, height: 20
        @root.data[:Metadata] = ref!({Type: :Metadata, Subtype: :XML, Filter: filter}.compact, metadata).tap { _1.uncompressed = true }
        unless profile == :none
          intent = Gamba::OutputIntent.new(profile: StringIO.new(profile), subtype: :GTS_PDFA1)
          @root.data[:OutputIntents] = [intent.dictionary(ref!({N: intent.components}, profile))]
        end
      end.render
      assert_equal kept, PdfObjects.new(Gamba.fill(source, {"name" => "Alice"}, font: dejavu_file)).catalog.key?("/Metadata"), [xml[0, 100], filter, profile.to_s.bytesize].inspect
    end

    print_ready = order_form(pdf_a: true, lang: "en", info: {Title: "Order", GTS_PDFXVersion: "PDF/X-4"}, values: false).to_s
    filled = PdfObjects.new(Gamba.fill(print_ready, {"name" => "Ελένη"}, font: dejavu_file))

    refute filled.catalog.key?("/OutputIntents")
    refute filled.info.key?("/GTS_PDFXVersion")
  end

  def test_a_pdf_a_form_filled_in_an_embedded_font_stays_pdf_a
    ["3a", "3b"].each do |flavour|
      blank = order_form(pdf_a: (flavour == "3a") ? :a : true, lang: "en", info: {Title: "Order"}, values: false).to_s
      filled = Gamba.fill(blank, {"name" => "Ελένη", "city" => "Zürich"}, font: dejavu_file)
      catalog = PdfObjects.new(filled).catalog

      assert catalog.key?("/OutputIntents")
      assert_valid filled, flavour
    end
  end

  def test_fill_in_an_embedded_font_adds_it_to_the_forms_fonts_under_a_name_of_its_own
    blank = Prawn::Document.new.tap { |d| d.text_field "name", at: [0, 700], width: 200, height: 20 }.render
    filled = Gamba.fill(blank, {"name" => "Ελένη"}, font: dejavu_file)
    resources = PdfObjects.new(filled).then { |objects| objects.value(objects.catalog["/AcroForm"])["/DR"] }

    assert_equal %w[/Helv /ZaDb], resources["/Font"].keys.sort.last(2)
    assert_includes resources["/Font"].keys, default_appearances(filled).fetch("name")[/\A\S+/]
    assert_includes output("pdftotext", write(filled), "-"), "Ελένη"
  end

  def test_combined_forms_keep_each_fields_font_under_a_name_of_its_own
    form = ->(name, font) { Prawn::Document.new { text_field(name, at: [0, 700], width: 200, height: 20, value: "Zoë", font:) }.render }
    dustismo = File.join(File.dirname(dejavu_file), "Dustismo_Roman.ttf")
    combined = Gamba.combine([form.call("plain", nil), form.call("dejavu", dejavu_file), form.call("dustismo", dustismo)])
    objects = PdfObjects.new(combined)
    fonts = objects.value(objects.value(objects.catalog["/AcroForm"])["/DR"])["/Font"]
    base_fonts = default_appearances(combined).transform_values { objects.value(fonts.fetch(_1[%r{\A/\S+}]))["/BaseFont"] }

    assert_equal "/Helvetica", base_fonts.fetch("plain")
    assert_match(/DejaVuSans\z/, base_fonts.fetch("dejavu"))
    assert_match(/Dustismo/, base_fonts.fetch("dustismo"))
    assert_equal({"dejavu" => "u:Alicia"}, acro_form_fields(Gamba.fill(combined, {"dejavu" => "Alicia"}, font: dejavu_file)).to_h { [_1["fullname"], _1["value"]] }.slice("dejavu"))

    indirect = Prawn::Document.new do
      field = text_field "red", at: [0, 700], width: 200, height: 20
      field.data[:DA] = ref!(PDF::Core::LiteralString.new("/Helv 12 Tf 1 0 0 rg"))
      acro_form[:DA] = ref!(PDF::Core::LiteralString.new("/Helv 9 Tf 0 g"))
      text_field "inherited", at: [0, 600], width: 200, height: 20
      state.page.dictionary.data[:Annots].last.data.delete(:DA)
    end.render
    appearances = default_appearances(Gamba.combine([form.call("dejavu", dejavu_file), indirect]))

    assert_equal({"red" => "/Helv 12 Tf 1 0 0 rg", "inherited" => "/Helv 9 Tf 0 g"}, appearances.slice("red", "inherited"))

    spaced = ->(name, base_font) do
      Prawn::Document.new do
        text_field(name, at: [0, 700], width: 200, height: 20).data[:DA] = PDF::Core::LiteralString.new("/Helv#20Bold 12 Tf 0 g")
        acro_form[:DR][:Font][:"Helv Bold"] = ref!({Type: :Font, Subtype: :Type1, BaseFont: base_font})
      end.render
    end
    combined = Gamba.combine([spaced.call("helvetica", :"Helvetica-Bold"), spaced.call("courier", :"Courier-Bold")])
    objects = PdfObjects.new(combined)
    fonts = objects.value(objects.value(objects.catalog["/AcroForm"])["/DR"])["/Font"]
    named = default_appearances(combined).transform_values { |appearance| objects.value(fonts.fetch(appearance[%r{\A/\S+}].gsub(/#(\h\h)/) { $1.hex.chr }))["/BaseFont"] }

    assert_equal({"helvetica" => "/Helvetica-Bold", "courier" => "/Courier-Bold"}, named)
  end

  def test_fill_in_an_embedded_font_shows_each_option_of_a_list_box_the_font_can_draw
    blank = Prawn::Document.new do
      widget = choice_field "city", at: [0, 700], width: 200, height: 60, options: %w[Paris Lyon Nice], list: true
      widget.data[:Opt] = ["Αθήνα", "Ελένη", "x\u{10FFFD}"].map { field_text(_1) }
    end.render
    filled = Gamba.fill(blank, {"city" => "Ελένη"}, font: dejavu_file)
    text = output("pdftotext", write(filled), "-")

    assert_includes text, "Αθήνα"
    assert_includes text, "x?"
  end

  private

  def order_form(values: true, **options)
    document = Gamba.document(margin: 36, **options)
    document.register_font "DejaVu", normal: dejavu_file
    document.style :default, font: "DejaVu"
    document.text "Order", role: :h1
    document.row(gap: 6) do |row|
      row.text "Name", width: 80
      row.text_field "name", tooltip: "Your name", value: values ? "Ελένη Martin" : nil
    end
    document.text_field "notes", value: values ? "Two lines\nof notes" : nil, multiline: true, tooltip: "Notes"
    document.text_field "code", value: values ? "12345" : nil, comb: true, max_length: 5, tooltip: "Code"
    document.check_box "agree", tooltip: "I agree to the terms", checked: values
    document.row(gap: 4) do |row|
      row.radio_button "size", value: "s", tooltip: "Size"
      row.radio_button "size", value: "m", selected: values
    end
    document.choice_field "country", options: %w[France Belgique], tooltip: "Country", value: values ? "Belgique" : nil
    document.choice_field "city", options: %w[Paris Liège Zürich], tooltip: "City", value: values ? "Liège" : nil, list: true
    document
  end

  def dejavu_file
    skip CORPUS_MISSING_MESSAGE unless File.directory?(NativeBench::DATA_DIRECTORY)
    File.join(NativeBench::DATA_DIRECTORY, "fonts", "DejaVuSans.ttf")
  end

  def assert_valid(pdf, flavour)
    require_verapdf

    assert_nil Gamba::PdfCheck.pdf_a_failure(pdf, flavour:)
  end

  def assert_raises_with(error, message, &)
    raised = assert_raises(error, &)
    assert_match message, raised.message
  end

  # A tool's output as the UTF-8 it is, whatever the locale reads it as.
  def output(*command)
    Open3.capture2(*command).first.force_encoding(Encoding::UTF_8)
  end

  def write(pdf)
    path = File.join(Dir.mktmpdir, "form.pdf")
    File.binwrite(path, pdf)
    path
  end

  TYPED = "Zürich Œuvre ½ €"

  # Every font of the file readers type in: TrueType in WinAnsiEncoding.
  def typing_fonts(pdf)
    PdfObjects.new(pdf).of_type("/Font").select { _1["/Subtype"] == "/TrueType" && _1["/Encoding"] == "/WinAnsiEncoding" }
  end

  # The file once a reader has typed text into the field, its value was (or none), and a viewer has drawn it: qpdf,
  # asked to draw appearances anew, draws the value in the font the field's default appearance names.
  def typed(pdf, name, text, was: nil)
    qdf = Open3.capture2("qpdf", "--qdf", "--object-streams=disable", write(pdf), "-", binmode: true).first
    value = "/V <FEFF#{text.encode(Encoding::UTF_16BE).unpack1("H*")}>"
    was ? qdf.sub!("/V (#{was})", value) : qdf.sub!("/T (#{name})") { "#{_1}\n  #{value}" }
    qdf.sub!("/Fields", "/NeedAppearances true\n  /Fields")
    source = write(Open3.capture2("fix-qdf", stdin_data: qdf, binmode: true).first)
    drawn = File.join(File.dirname(source), "typed.pdf")
    system("qpdf", "--generate-appearances", source, drawn, exception: true)
    File.binread(drawn)
  end

  # Each field's default appearance by its name.
  def default_appearances(pdf)
    objects = JSON.parse(output("qpdf", "--json=2", "--json-key=qpdf", write(pdf))).fetch("qpdf").last
    objects.values.filter_map { _1["value"] }.grep(Hash).select { _1.key?("/DA") && _1.key?("/T") }.to_h { [_1["/T"].delete_prefix("u:"), _1["/DA"].delete_prefix("u:")] }
  end

  def acro_form_fields(pdf)
    JSON.parse(output("qpdf", "--json=2", "--json-key=acroform", write(pdf))).fetch("acroform").fetch("fields")
  end
end
