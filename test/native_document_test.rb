# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/pdf_objects"
require "gamba/prawn"
require "open3"
require "stringio"

# Gamba.document, Gamba's own API over a Prawn document, and Prawn::Document#gamba, which opens it inside Prawn code.
class NativeDocumentTest < Minitest::Test
  FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")
  BOLD_FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans-Bold.ttf")
  LATIN_FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/Dustismo_Roman.ttf")
  KAI_FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/gkai00mp.ttf")

  def test_an_unknown_style_or_font_names_the_nearest_one
    document = Gamba.document
    document.style :heading, size: 18
    style_error = assert_raises(ArgumentError) { document.text "Report", style: :headng }
    font_error = assert_raises(Prawn::Errors::UnknownFont) { Prawn::Document.new { font "Helvetca" } }

    assert_equal "unknown style :headng (did you mean :heading?): defined styles are :heading", style_error.message
    assert_equal 'Helvetca (normal) is not a known font (did you mean "Helvetica"?).', font_error.message
    assert_equal "Zzzz (normal) is not a known font.", assert_raises(Prawn::Errors::UnknownFont) { Prawn::Document.new { font "Zzzz" } }.message
  end

  def test_fallback_fonts_draw_what_the_text_font_lacks_and_an_error_names_the_character
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    [Gamba.document(fallback_fonts: ["DejaVu"]), Gamba.document.fallback_fonts("DejaVu")].each do |document|
      document.register_font "DejaVu", normal: FONT, bold: BOLD_FONT
      document.text "Hello alice Ελένη"
      objects = PdfObjects.new(document.to_s)

      assert_match(%r{/F1\.0 12 Tf\n\[\(Hello alice \)\] TJ.*/F2\.\d 12 Tf}m, objects.content(objects.pages.first))
    end
    assert_raises(ArgumentError) { Gamba.document.fallback_fonts(:DejaVu) }
  end

  def test_a_character_no_font_has_raises_naming_it_and_the_fonts_tried
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    in_helvetica = assert_raises(Prawn::Errors::IncompatibleStringEncoding) { Gamba.document.tap { _1.text "Hello Ελένη" }.to_s }
    in_a_file, in_a_span = ["Жанна", ["Hello ", {text: "Жанна", font: "Dustismo"}]].map do |content|
      assert_raises(Prawn::Errors::IncompatibleStringEncoding) do
        Gamba.document(fallback_fonts: ["Courier"]).tap { |document|
          document.register_font "Dustismo", normal: LATIN_FONT
          document.text content, font: "Dustismo"
        }.to_s
      end
    end
    invalid = assert_raises(Prawn::Errors::IncompatibleStringEncoding) { Gamba.document.tap { _1.text "caf\xE9" }.to_s }

    assert_equal 'the text "Hello Ελένη": "Ε" (U+0395) is in none of the fonts tried: "Helvetica". Name a font that has it in fallback_fonts, or set Gamba.last_resort_font to one.', in_helvetica.message
    assert_includes in_a_file.message, '"Ж" (U+0416) is in none of the fonts tried: "Dustismo", "Courier".'
    assert_includes in_a_span.message, '"Ж" (U+0416) is in none of the fonts tried: "Dustismo", "Courier".'
    assert_includes invalid.message, 'not valid UTF-8: "\xE9"'
  end

  def test_text_its_encoding_cannot_read_raises_naming_the_box
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    laid_out, parsed = [{}, {inline_format: true}].map do |options|
      assert_raises(Prawn::Errors::IncompatibleStringEncoding) do
        Gamba.document.tap { |document|
          document.register_font "DejaVu", normal: FONT
          document.text "caf\xC3 alice", font: "DejaVu", **options
        }.to_s
      end
    end

    assert_match(/\Athe text "caf. alice": Your document includes text that is not valid UTF-8: "\\xC3"/, laid_out.message)
    assert_match(/\AYour document includes text that is not valid UTF-8: "\\xC3"/, parsed.message)
  end

  def test_text_in_another_encoding_is_checked_as_unicode
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    document = Gamba.document
    document.register_font "Dustismo", normal: LATIN_FONT
    document.text "cœur 3 €".encode("Windows-1252"), font: "Dustismo"

    assert_equal "cœur 3 €", glyphs(document.to_s).map(&:first).join
  end

  def test_the_last_resort_font_draws_what_every_other_font_lacks_in_every_face_and_box
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Gamba.last_resort_font = Pathname.new(FONT)
    document = Gamba.document(fallback_fonts: ["Courier"])
    document.header { |header| header.text "Ελένη" }
    document.text "Hello alice Ελένη"
    document.text "Ελένη", weight: :bold, italic: true
    document.table([{name: "Ελένη"}, {name: "<b>Ελένη</b> bob"}]) { |table| table.row(2).inline_format = true }
    pdf = document.to_s

    assert_equal 1, uncompressed(pdf).b.scan(%r{/BaseFont /\w{6}\+DejaVuSans\b}n).size
    assert_equal "Hello alice ΕλένηΕλένηNameΕλένηΕλένη bobΕλένη", glyphs(pdf).map(&:first).join
  ensure
    Gamba.last_resort_font = nil
  end

  def test_the_last_resort_font_is_a_font_file
    assert_raises(ArgumentError) { Gamba.last_resort_font = "missing.ttf" }
    assert_raises(ArgumentError) { Gamba.last_resort_font = 3 }
    assert_raises(ArgumentError) { Gamba.last_resort_font = __FILE__ }
    Tempfile.create(["text", ".ttf"]) { |file| assert_raises(ArgumentError) { Gamba.last_resort_font = file.tap { _1.write("alice") && _1.flush }.path } }
    assert_nil Gamba.last_resort_font
  end

  # Read as a collection, a single font never finishes rendering.
  def test_the_last_resort_font_is_named_for_what_it_holds
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Tempfile.create(["single", ".ttc"]) do |file|
      file.binmode
      file.write(File.binread(FONT))
      file.flush

      assert_raises(ArgumentError) { Gamba.last_resort_font = file.path }
    end
    Gamba.last_resort_font = File.join(File.dirname(FONT), "DejaVuSans.ttc")

    assert_equal File.join(File.dirname(FONT), "DejaVuSans.ttc"), Gamba.last_resort_font
  ensure
    Gamba.last_resort_font = nil
  end

  def test_the_last_resort_font_can_be_a_woff2_font
    woff2 = File.join(Oracle::ROOT, "test/fixtures/fonts/DejaVuSans-Subset.woff2")
    Gamba.last_resort_font = woff2

    assert_equal woff2, Gamba.last_resort_font
    Tempfile.create(["font", ".woff2"]) do |file|
      file.binmode
      file.write(File.binread(File.join(Oracle::ROOT, "test/fixtures/fonts/DejaVuSans-Subset.ttf")))
      file.flush

      assert_raises(ArgumentError) { Gamba.last_resort_font = file.path }
    end
  ensure
    Gamba.last_resort_font = nil
  end

  def test_lines_tabs_and_break_opportunities_need_no_glyph
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    document = Gamba.document
    document.register_font "Dustismo", normal: LATIN_FONT
    document.text "alice\tbob\r\ncarol​dan­eve", font: "Dustismo"

    assert_equal "alicebobcaroldaneve", glyphs(document.to_s).map(&:first).join.delete("^a-z")
  end

  # Prawn draws a character its font lacks as an empty box, whatever it is passed: only Gamba's own API falls back.
  def test_prawn_code_keeps_drawing_what_its_font_lacks
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    Gamba.last_resort_font = FONT
    prawn = Prawn::Document.new { font LATIN_FONT }
    prawn.text "Жанна"
    prawn.gamba.text "alice"
    prawn.text "Жанна", fallback: :auto
    prawn.table([["Жанна"]], cell_style: {fallback: :auto, automatic_fallback: true})
    in_helvetica = assert_raises(Prawn::Errors::IncompatibleStringEncoding) { Prawn::Document.new { text "Ελένη" } }

    assert_includes in_helvetica.message, '"Ε" (U+0395) is not one of them.'
    refute_includes uncompressed(prawn.render).b, "DejaVuSans".b
  ensure
    Gamba.last_resort_font = nil
  end

  def test_the_last_resort_font_draws_in_a_font_without_family_and_in_its_face
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Gamba.last_resort_font = FONT
    document = Gamba.document
    document.register_font "DejaVu", normal: FONT, bold: BOLD_FONT
    document.fallback_fonts "DejaVu"
    document.text "Hello Ελένη", font: LATIN_FONT
    document.text "Hello Ελένη", font: "Courier-Bold"
    document.text "Ελένη", weight: :bold
    document.table([{name: "Ελένη"}], cell: {font: LATIN_FONT}, header: {weight: :normal})
    glyphs = glyphs(document.to_s)

    assert_equal "Hello ΕλένηHello ΕλένηΕλένηNameΕλένη", glyphs.map(&:first).join
    assert_equal ["DejaVuSans-Bold"], glyphs[22, 5].map { _1[1] }.uniq
  ensure
    Gamba.last_resort_font = nil
  end

  def test_invisible_characters_never_raise_and_stay_with_their_neighbours
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    Gamba.last_resort_font = FONT
    document = Gamba.document
    document.register_font "Dustismo", normal: LATIN_FONT
    document.text "alice​Ελένη‍﻿‎⁠️ bob"
    document.text "alice‍bob‌‏carol", font: "Dustismo"

    assert_equal "aliceΕλένηbobalicebobcarol", glyphs(document.to_s).map(&:first).join.gsub(/[\s\p{Default_Ignorable_Code_Point}]/, "")
  ensure
    Gamba.last_resort_font = nil
  end

  def test_a_table_cell_is_measured_at_its_size_in_its_fallback_font
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Gamba.last_resort_font = FONT
    prawn = Prawn::Document.new
    cell = Prawn::Table::Cell::Text.new(prawn, [0, 0], content: "Ελένη", size: 30)
    cell.automatic_fallback!
    width = nil
    prawn.font(FONT) { width = prawn.width_of("Ελένη", size: 30) }

    assert_in_delta width, cell.natural_content_width, 0.5
  ensure
    Gamba.last_resort_font = nil
  end

  # The narrowest a cell may be is the width of an "M" in its font, never drawn: no fallback measures it.
  def test_a_table_cell_in_a_font_without_m_is_sized
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    without_m_in_truetype_fonts do
      document = Gamba.document { |gamba| gamba.table([{sku: "alice"}], columns: {sku: {title: "sku"}}, cell: {font: LATIN_FONT}, header: {weight: :normal}) }

      assert_equal "skualice", glyphs(document.to_s).map(&:first).join
    end
  end

  def test_a_zero_width_space_stays_a_break_in_a_truetype_font_without_it
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    document = Gamba.document
    document.register_font "Dustismo", normal: LATIN_FONT
    document.stack(width: 70) { |stack| stack.text "alicealice​bobbobbob", font: "Dustismo" }

    assert_equal %w[alicealice bobbobbob], lines(document.to_s)
  end

  def test_controls_never_raise
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    document = Gamba.document
    document.register_font "Dustismo", normal: LATIN_FONT
    document.text "alice\vbob\fcarol\u0085dan", font: "Dustismo"

    assert_equal "alicebobcaroldan", lines(document.to_s).join.delete("^a-z")
  end

  def test_a_face_of_its_own_falls_back_to_the_regular
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    prawn = Prawn::Document.new
    prawn.font_families.update("Thin" => {normal: LATIN_FONT, light: LATIN_FONT}, "DejaVu" => {normal: FONT, light: FONT})
    prawn.gamba.fallback_fonts "DejaVu"
    prawn.font("Thin", style: :light) { prawn.gamba.text "alice Жанна" }

    assert_equal ["alice Жанна"], lines(prawn.render)
  end

  def test_an_inline_formatted_cell_is_measured_run_by_run
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Gamba.last_resort_font = FONT
    prawn = Prawn::Document.new
    prawn.font_families["DejaVu"] = {normal: FONT, bold: BOLD_FONT}
    cell = Prawn::Table::Cell::Text.new(prawn, [0, 0], content: "<b>Жанна</b>", size: 30, inline_format: true, font: "DejaVu")
    cell.automatic_fallback!
    width = nil
    prawn.font(BOLD_FONT) { width = prawn.width_of("Жанна", size: 30) }
    document = Gamba.document
    document.register_font "DejaVu", normal: FONT, bold: BOLD_FONT
    document.table([{name: %(<font name="Courier">Ελένη</font> bob)}], cell: {font: "DejaVu"}) { |table| table.row(1).inline_format = true }

    assert_in_delta width, cell.natural_content_width, 0.5
    assert_equal ["Name", "Ελένη bob"], lines(document.to_s)
  ensure
    Gamba.last_resort_font = nil
  end

  def test_a_styling_block_measures_cells_with_their_fallback
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Gamba.last_resort_font = FONT
    document = Gamba.document
    document.table([{name: "Ελένη"}]) { |table| table.cells.min_width }

    assert_equal %w[Name Ελένη], lines(document.to_s)
  ensure
    Gamba.last_resort_font = nil
  end

  def test_the_last_resort_font_stays_out_of_the_documents_families
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Gamba.last_resort_font = FONT
    document = Gamba.document
    document.text "Ελένη"
    document.to_s
    last_resort = document.prawn.font_registry.values.find { _1.name == FONT }

    assert_equal Gamba::Document::DEFAULT_FONT_FEATURES, last_resort.options[:features]
    refute document.prawn.font_families.any? { |_family, faces| faces.values.any? { _1 == FONT || (_1.is_a?(Hash) && _1[:file] == FONT) } }
    assert_raises(ArgumentError) { document.text "alice", font: FONT, weight: :bold }
  ensure
    Gamba.last_resort_font = nil
  end

  def test_texts_and_fallbacks_given_by_file_fall_back
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    document = Gamba.document(fallback_fonts: [FONT])
    document.text "alice Жанна", font: LATIN_FONT

    assert_equal ["alice Жанна"], lines(document.to_s)
  end

  def test_a_bold_face_named_for_itself_falls_back_in_bold
    skip CORPUS_MISSING_MESSAGE unless File.exist?(BOLD_FONT)

    document = Gamba.document
    document.register_font "DejaVu", normal: FONT, bold: BOLD_FONT
    document.fallback_fonts "DejaVu"
    document.text "alice Ελένη", font: "Courier-Bold"

    assert_equal ["DejaVuSans-Bold"], glyphs(document.to_s).last(5).map { _1[1] }.uniq
  end

  def test_a_joiner_stays_in_the_run_of_the_character_it_follows
    skip CORPUS_MISSING_MESSAGE unless File.exist?(KAI_FONT)

    document = Gamba.document(fallback_fonts: [KAI_FONT])
    document.register_font "DejaVu", normal: FONT
    document.text "中‍文", font: "DejaVu"

    assert_equal [["中", "GBZenKai-Medium"], ["文", "GBZenKai-Medium"]], glyphs(document.to_s).map { _1.first(2) }
  end

  def test_a_zero_width_space_after_a_fallback_run_still_breaks_the_line
    skip CORPUS_MISSING_MESSAGE unless File.exist?(KAI_FONT)

    document = Gamba.document(fallback_fonts: [KAI_FONT])
    document.stack(width: 100) { |stack| stack.text "Жанна​Жанна​Жанна" }

    assert_equal %w[Жанна Жанна Жанна], lines(document.to_s)
  end

  def test_a_span_in_a_bold_face_falls_back_in_bold_whichever_call_loaded_it
    skip CORPUS_MISSING_MESSAGE unless File.exist?(BOLD_FONT)

    document = Gamba.document
    document.register_font "DejaVu", normal: FONT, bold: BOLD_FONT
    document.fallback_fonts "DejaVu"
    document.prawn.font("Courier-Bold", style: :normal)
    document.text ["alice ", {text: "Ελένη", font: "Courier-Bold"}]

    assert_equal ["DejaVuSans-Bold"], glyphs(document.to_s).last(5).map { _1[1] }.uniq
    assert Prawn::Document.new.find_font(BOLD_FONT).bold?
    refute Prawn::Document.new.find_font(FONT).bold?
  end

  def test_separators_and_spaces_a_font_lacks_never_raise
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    document = Gamba.document
    document.register_font "Dustismo", normal: LATIN_FONT
    document.text "alice bob carol dan", font: "Dustismo"

    assert_equal "alicebobcarol dan", lines(document.to_s).join.delete("^a-z ")
  end

  def test_combining_marks_stay_with_their_base_and_compose_when_the_font_needs_it
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Gamba.last_resort_font = FONT
    document = Gamba.document
    document.text "café Έλένη"

    assert_equal "café Έλένη", glyphs(document.to_s).map(&:first).join
    assert_equal %w[Helvetica Helvetica Helvetica Helvetica], glyphs(document.to_s).first(4).map { _1[1] }
  ensure
    Gamba.last_resort_font = nil
  end

  def test_line_and_paragraph_separators_break_lines
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    document = Gamba.document
    document.register_font "Dustismo", normal: LATIN_FONT
    document.text "alice bob"
    document.text "alice bob", font: "Dustismo"
    glyphs = glyphs(document.to_s)

    assert_equal %w[alice bob alice bob], lines(document.to_s)
    assert_equal [["Helvetica"] * 8, ["DustismoRoman"] * 8], glyphs.map { _1[1] }.each_slice(8).to_a
  end

  def test_a_space_a_font_lacks_falls_back_like_any_character
    skip CORPUS_MISSING_MESSAGE unless File.exist?(KAI_FONT)

    document = Gamba.document(fallback_fonts: [KAI_FONT])
    document.register_font "Dustismo", normal: LATIN_FONT
    document.text "alice　bob", font: "Dustismo"

    assert_equal ["alice bob"], lines(document.to_s)
    assert_equal "GBZenKai-Medium", glyphs(document.to_s)[5][1]
  end

  def test_a_space_no_font_has_is_drawn_as_a_space_that_keeps_its_breaking
    skip CORPUS_MISSING_MESSAGE unless File.exist?(LATIN_FONT)

    document = Gamba.document
    document.register_font "Dustismo", normal: LATIN_FONT
    document.stack(width: 45) do |stack|
      stack.text "alice 10 000", font: "Dustismo"
      stack.text "alice bob", font: "Dustismo"
    end

    assert_equal ["alice", "10 000", "alice", "bob"], lines(document.to_s)
  end

  def test_a_soft_hyphen_is_drawn_in_a_font_that_has_it
    skip CORPUS_MISSING_MESSAGE unless File.exist?(KAI_FONT)

    document = Gamba.document(fallback_fonts: [KAI_FONT])
    document.stack(width: 40) { |stack| stack.text "alice Жа­нна" }
    glyphs = glyphs(document.to_s)

    assert_equal ["alice", "Жа-", "нна"], lines(document.to_s)
    assert_equal "Helvetica", glyphs.find { _1.first == "-" }[1]
  end

  # A .notdef would be as wide as an ideograph, 12 pt here; a space is 6 pt.
  def test_a_no_break_space_no_font_has_is_a_plain_space_in_a_font_without_one
    skip CORPUS_MISSING_MESSAGE unless File.exist?(KAI_FONT)

    document = Gamba.document
    document.register_font "Kai", normal: KAI_FONT
    document.text "10 000", font: "Kai"

    assert_equal [["1", 36.0], ["0", 42.0], [" ", 48.0], ["0", 54.0]], glyphs(document.to_s).first(4).map { [_1[0], _1[3]] }
  end

  def test_a_truetype_font_reads_text_in_any_encoding_as_unicode
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    font = Prawn::Document.new.find_font(FONT)

    assert font.glyphs_present?("cœur 3 €".encode("Windows-1252"))
    refute font.glyphs_present?("caf\xE9")
    assert Gamba::Layout::AutomaticFallback.covers?(font, "alice\r\n\tbob")
  end

  def test_the_block_receives_the_document_and_keeps_its_own_self
    @greeting = "Hello"
    document = Gamba.document { |yielded| yielded.text @greeting }

    assert_instance_of Gamba::Document, document
    assert_equal "Hello", glyphs(document.to_s).map(&:first).join
  end

  def test_an_unknown_document_option_raises_with_the_nearest_and_the_accepted_ones
    error = assert_raises(ArgumentError) { Gamba.document(page_sise: "A4") }

    assert_equal "unknown option :page_sise (did you mean :page_size?): accepted options are #{Gamba::Document::OPTIONS.map(&:inspect).join(", ")}", error.message
  end

  def test_an_unknown_text_attribute_raises_with_the_nearest_and_the_accepted_ones
    error = assert_raises(ArgumentError) { Gamba.document.text("Hello", colour: "ff0000", sise: 3, wibble: 1) }

    assert_match(/\Aunknown options :colour \(did you mean :color\?\), :sise \(did you mean :size\?\), :wibble: accepted options are :font, :size, :weight, :italic, :color, :align, :justify, :leading, :line_height, :inline_format, :wrap, :widows, :orphans, :keep_with_next, :role, :lang, :overflow, :min_size, :hyphenate, :trim\z/, error.message)
  end

  def test_an_unknown_style_attribute_raises_when_the_style_is_defined
    assert_raises(ArgumentError) { Gamba.document.style(:title, sise: 18) }
  end

  def test_an_undefined_style_raises_with_the_defined_ones
    document = Gamba.document
    document.style :title, size: 18
    error = assert_raises(ArgumentError) { document.text "Hello", style: :titel }

    assert_equal "unknown style :titel (did you mean :title?): defined styles are :title", error.message
  end

  def test_an_unknown_weight_raises
    assert_raises(ArgumentError) { Gamba.document.text("Hello", weight: :heavy) }
  end

  def test_a_named_style_sets_what_the_call_leaves_out
    document = Gamba.document
    document.style :title, size: 18, weight: :bold
    document.text "A", style: :title
    document.text "B", style: :title, size: 9, italic: true
    document.text "C"

    assert_equal [["A", "Helvetica-Bold", 18.0], ["B", "Helvetica-BoldOblique", 9.0], ["C", "Helvetica", 12.0]], glyphs(document.to_s).map { _1.first(3) }
  end

  def test_the_default_style_applies_to_every_text
    document = Gamba.document
    document.style :default, font: "Courier", size: 10
    document.style :title, size: 18
    document.text "A"
    document.text "B", style: :title

    assert_equal [["A", "Courier", 10.0], ["B", "Courier", 18.0]], glyphs(document.to_s).map { _1.first(3) }
  end

  # Prawn's table sizes its columns in the document's font: a native cell is measured in its own.
  # Prawn's inline formatting measures without the cell's style: the bold header was sized in regular.
  def test_an_inline_formatted_header_in_a_font_of_its_own_is_sized_in_it
    table = ->(cell, ambient) {
      Gamba.document { |document|
        document.prawn.font(ambient) if ambient
        document.stack { |stack| stack.table([{sku: "S", description: "G"}], columns: {sku: {title: "Reference number"}, description: {title: "Item"}}, cell:) { |prawn_table| prawn_table.row(0).inline_format = true } }
      }
    }

    assert_equal glyphs(table.call({font: "Helvetica"}, nil).to_s), glyphs(table.call({font: "Helvetica"}, "Courier").to_s)
  end

  def test_a_standard_name_registered_without_bold_takes_the_standard_face_as_in_prawn
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    document = Gamba.document { |gamba| gamba.register_font "Helvetica", normal: FONT }
    document.text "x", font: "Helvetica", weight: :bold
    document.stack { |stack| stack.table([{a: "b"}], cell: {font: "Helvetica"}) }

    assert_match(/%%EOF/, document.to_s)
  end

  def test_a_table_sizes_its_columns_in_its_font_whatever_the_documents
    table = ->(document) { document.stack { |stack| stack.table([{sku: "SKU1", description: "Gadget, deluxe edition"}], columns: {sku: {}, description: {}}, cell: {font: "Courier"}) } }
    in_helvetica = Gamba.document { |document| document.text "Intro" }.tap(&table)
    in_courier = Gamba.document { |document| document.text "Intro" }.tap { |document| document.prawn.font("Courier") }.tap(&table)

    assert_equal glyphs(in_courier.to_s).drop(5), glyphs(in_helvetica.to_s).drop(5)
  end

  # Prawn's table places a cell's text by the document's current size too: a native document's is its :default style's.
  def test_a_table_of_a_native_document_draws_the_same_whatever_size_prawn_was_left_at
    pages = [nil, 18].map do |prawn_size|
      Gamba.document do |document|
        document.style :default, size: 10
        document.prawn.font_size = prawn_size if prawn_size
        document.table [{sku: "SKU1"}], cell: {size: 9}
      end.to_s
    end

    assert_equal glyphs(pages.first), glyphs(pages.last)
  end

  def test_a_table_in_a_cell_is_drawn_in_the_font_it_was_sized_in
    document = Gamba.document { |gamba| gamba.stack(width: 300) { |stack| stack.table([{sku: "SKU1", parts: [["WWWWMMMM WWMM"]]}], cell: {font: "Courier"}) } }

    assert_equal "SkuPartsSKU1WWWWMMMMWWMM", glyphs(document.to_s).map(&:first).join.delete(" ")
  end

  def test_a_prawn_table_in_a_cell_is_drawn_in_the_font_it_was_sized_in
    document = Gamba.document
    document.style :default, font: "Courier"
    inner = document.prawn.make_table([["filling little list"]])
    document.stack(width: 300) { |stack| stack.table([{sku: "SKU1", parts: inner}]) }

    assert_equal "SkuPartsSKU1fillinglittlelist", glyphs(document.to_s).map(&:first).join.delete(" ")
  end

  def test_a_colored_text_renders_under_prawn_debug
    debug = Prawn.debug
    Prawn.debug = true
    document = Gamba.document { |gamba| gamba.text "Red", color: "ff0000" }

    assert_equal "Red", glyphs(document.to_s).map(&:first).join
  ensure
    Prawn.debug = debug
  end

  def test_a_cell_the_styling_block_sets_in_another_font_is_sized_in_it
    rows = [{sku: "SKU1", description: "Gadget, deluxe edition"}]
    document = Gamba.document { |gamba| gamba.stack(width: 220) { |stack| stack.table(rows, columns: {sku: {}, description: {}}) { |table| table.column(1).font = "Courier" } } }

    # Sized in Helvetica, the narrower, the description wrapped on two lines.
    assert_equal 1, glyphs(document.to_s).select { _1[1] == "Courier" && _1.first != " " }.map(&:last).uniq.size
  end

  # As a text: the style of the Prawn code around the table changes neither what its cells draw nor their size.
  def test_a_table_in_a_bold_or_italic_document_stays_regular
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    words = %w[Gadget deluxe edition with spare parts toolkit and manual]
    table = lambda do |document|
      document.register_font "DejaVuSans", normal: FONT, bold: BOLD_FONT
      document.stack(width: 200) { |stack| stack.table([{sku: "SKU1", description: words.join(" ")}], columns: {sku: {}, description: {}}, cell: {font: "DejaVuSans"}) }
    end
    pdfs = %i[bold italic].map do |style|
      Prawn::Document.new do
        font "Times-Roman", style: style
        gamba(&table)
      end.render
    end
    regular = Gamba.document(&table)

    assert_equal "SkuDescriptionSKU1#{words.join}", glyphs(regular.to_s).map(&:first).join.delete(" ")
    pdfs.each { |pdf| assert_equal glyphs(regular.to_s), glyphs(pdf) }
  end

  def test_a_table_lays_out_the_same_tagged_or_not
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    table = lambda do |document|
      document.register_font "DejaVuSans", normal: FONT, bold: BOLD_FONT
      document.style :default, font: "DejaVuSans", size: 9
      document.stack { |stack| stack.table([{sku: "SKU1", description: "Gadget, deluxe edition"}], columns: {sku: {title: "SKU"}, description: {}}) }
      # Measured through Prawn's inline formatting, which takes no style from the options.
      document.stack { |stack| stack.table([{sku: "SKU1", description: "Gadget"}], columns: {sku: {}, description: {}}) { |prawn_table| prawn_table.row(0).inline_format = true } }
    end
    # The same lang: on both, since a table hyphenates in its document's language.
    plain = Gamba.document(lang: "en", &table)
    tagged = Gamba.document(pdf: :ua, lang: "en", info: {Title: "Table"}, &table)

    assert_equal glyphs(tagged.to_s), glyphs(plain.to_s)
  end

  def test_a_native_call_draws_what_the_prawn_call_draws
    native = Gamba.document(margin: 50) { |document| document.text "Hello", size: 18, color: "ff0000", align: :right, weight: :bold }
    prawn = Prawn::Document.new(margin: 50) { text "Hello", size: 18, color: "ff0000", align: :right, style: :bold }

    assert_equal prawn.render, native.to_s
  end

  def test_lang_is_written_in_the_catalog
    assert_includes uncompressed(Gamba.document(lang: "fr-FR").to_s), "/Lang (fr-FR)"
    assert_includes uncompressed(Prawn::Document.new(lang: "en").render), "/Lang (en)"
    refute_includes uncompressed(Prawn::Document.new.render), "/Lang"
  end

  def test_draw_calls_the_component_with_the_document
    component = ->(document) { document.text "Drawn" }
    document = Gamba.document

    assert_same document, document.draw(component)
    assert_equal "Drawn", glyphs(document.to_s).map(&:first).join
  end

  def test_write_takes_a_path_or_an_io
    document = Gamba.document { |yielded| yielded.text "Hello" }
    io = StringIO.new
    document.write(io)

    Dir.mktmpdir do |directory|
      path = File.join(directory, "hello.pdf")
      document.write(path)

      assert_equal io.string.b, File.binread(path)
    end
    assert io.string.start_with?("%PDF-")
  end

  def test_prawn_is_the_document_underneath
    document = Gamba.document
    document.prawn.text "From Prawn"
    document.text "From Gamba"

    assert_equal "From PrawnFrom Gamba", glyphs(document.to_s).map(&:first).join
  end

  def test_a_gamba_block_in_prawn_code_draws_from_the_cursor_and_leaves_it_below
    bridged = Prawn::Document.new do
      text "Before"
      gamba { |document| document.text "Native", size: 18 }
      text "After"
    end
    plain = Prawn::Document.new do
      text "Before"
      text "Native", size: 18
      text "After"
    end

    assert_equal plain.render, bridged.render
  end

  def test_gamba_blocks_of_one_prawn_document_share_their_styles
    pdf = Prawn::Document.new do
      gamba { |document| document.style :title, size: 18 }
      gamba { |document| document.text "A", style: :title }
    end

    assert_equal [["A", "Helvetica", 18.0]], glyphs(pdf.render).map { _1.first(3) }
  end

  def test_a_registered_font_uses_its_ligatures_and_kerning_in_every_face
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)
    native = Gamba.document do |document|
      document.register_font "DejaVu", normal: FONT, bold: BOLD_FONT
      document.style :default, font: "DejaVu"
      document.text "AVATAR office"
      document.text "AVATAR office", weight: :bold
    end
    prawn = Prawn::Document.new
    prawn.font_families.update("DejaVu" => {normal: FONT, bold: BOLD_FONT})
    prawn.font("DejaVu")
    prawn.text "AVATAR office"
    prawn.text "AVATAR office", style: :bold

    native_lines = glyphs(native.to_s).slice_when { |previous, following| previous.last != following.last }.to_a
    prawn_lines = glyphs(prawn.render).slice_when { |previous, following| previous.last != following.last }.to_a

    assert_equal 2, native_lines.size
    native_lines.zip(prawn_lines).each do |native_line, prawn_line|
      assert_equal "AVATAR office", native_line.map(&:first).join
      assert_operator native_line.last[3], :<, prawn_line.last[3], "kerning and the fi ligature bring the last glyph closer"
    end
  end

  def test_a_font_given_by_its_file_uses_its_ligatures_and_kerning
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)
    native = Gamba.document { |document| document.text "AVATAR office", font: FONT }
    prawn = Prawn::Document.new { font(FONT) { text "AVATAR office" } }

    assert_operator glyphs(native.to_s).last[3], :<, glyphs(prawn.render).last[3]
  end

  # Prawn raised BadFontFamily, which names neither the font nor the face.
  def test_a_font_given_by_its_file_has_no_bold_and_says_so
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    text = assert_raises(ArgumentError) { Gamba.document { |document| document.text "Bold", font: FONT, weight: :bold } }
    assert_includes text.message, "is a single face, without bold: register its faces"
    table = assert_raises(ArgumentError) { Gamba.document { |document| document.stack { |stack| stack.table([{sku: "SKU1"}], cell: {font: FONT}) } } }
    assert_includes table.message, "or header: {weight: :normal}"
    regular = Gamba.document { |document| document.stack { |stack| stack.table([{sku: "SKU1"}], cell: {font: FONT}, header: {weight: :normal}) } }
    assert_equal "SkuSKU1", glyphs(regular.to_s).map(&:first).join
    widths = nil
    measured = Gamba.document { |document| document.stack { |stack| stack.table([{sku: "SKU1"}], cell: {font: FONT}, header: {weight: :normal}) { |table| widths = table.cells.map(&:natural_content_width) } } }
    assert_equal "SkuSKU1", glyphs(measured.to_s).map(&:first).join
    assert widths.all?(&:positive?)
    inherited = Prawn::Document.new do |prawn|
      prawn.font FONT
      prawn.gamba { |document| document.stack { |stack| stack.table([{sku: "SKU1"}], header: {weight: :normal}) } }
    end
    assert_equal "SkuSKU1", glyphs(inherited.render).map(&:first).join
  end

  def test_a_face_a_font_lacks_says_what_to_name_instead
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    registered = assert_raises(ArgumentError) do
      Gamba.document do |document|
        document.register_font "Body", normal: FONT
        document.text "Italic", font: "Body", italic: true
      end
    end
    assert_includes registered.message, %("Body" is registered without italic: register its faces)
    standard = assert_raises(ArgumentError) { Gamba.document { |document| document.text "Bold", font: "Courier-Bold", weight: :bold } }
    assert_includes standard.message, %("Courier-Bold" is one face of Courier: name the family, font: "Courier")
    oblique = assert_raises(ArgumentError) { Gamba.document { |document| document.text "Italic", font: "Helvetica-Oblique", italic: true } }
    assert_includes oblique.message, %("Helvetica-Oblique" is one face of Helvetica)
    in_table = assert_raises(ArgumentError) { Gamba.document { |document| document.stack { |stack| stack.table([{a: "b"}], cell: {font: "Courier-Bold"}) } } }
    assert_includes in_table.message, %(font: "Courier", with weight: :bold in its columns)
    oblique_header = assert_raises(ArgumentError) { Gamba.document { |document| document.stack { |stack| stack.table([{a: "b"}], cell: {font: "Courier-Oblique"}) } } }
    assert_includes oblique_header.message, %(font: "Courier", with italic: true in its columns; or header: {weight: :normal})
    followed = Gamba.document { |document| document.stack { |stack| stack.table([{a: "b"}], cell: {font: "Courier"}, columns: {a: {italic: true}}) } }
    assert_equal "Ab", glyphs(followed.to_s).map(&:first).join
    unregistered = assert_raises(ArgumentError) do
      Gamba.document do |document|
        document.prawn.font_families.delete("Courier")
        document.text "Bold", font: "Courier", weight: :bold
      end
    end
    refute_includes unregistered.message, "one face of Courier"
    regular = assert_raises(ArgumentError) do
      Gamba.document do |document|
        document.prawn.font_families.delete("Courier")
        document.text "Bold", font: "Courier-Bold", weight: :bold
      end
    end
    assert_includes regular.message, %("Courier-Bold" is one face of a standard font, without bold: register its faces)
    overridden = assert_raises(ArgumentError) do
      Gamba.document do |document|
        document.register_font "Helvetica", normal: FONT, bold: FONT
        document.text "Bold", font: "Helvetica-Bold", weight: :bold
      end
    end
    assert_includes overridden.message, %("Helvetica-Bold" is one face of a standard font, without bold: register its faces)
    bold_oblique = assert_raises(ArgumentError) { Gamba.document { |document| document.text "Both", font: "Courier-Bold", italic: true } }
    assert_includes bold_oblique.message, %(font: "Courier", with weight: :bold, italic: true)
    single = assert_raises(ArgumentError) do
      Gamba.document do |document|
        document.prawn.font_families.update("Body" => {normal: FONT})
        document.text "Bold", font: FONT, weight: :bold
      end
    end
    assert_includes single.message, "is a single face, without bold: register its faces"
    symbol = assert_raises(ArgumentError) { Gamba.document { |document| document.text "Bold", font: "Symbol", weight: :bold } }
    assert_equal %("Symbol" is a standard font of one face, without bold), symbol.message
    path = assert_raises(ArgumentError) { Gamba.document { |document| document.text "Bold", font: Pathname(FONT), weight: :bold } }
    assert_includes path.message, %(#{FONT.inspect} is a single face)
    header = assert_raises(ArgumentError) do
      Gamba.document do |document|
        document.register_font "Body", normal: FONT, bold: FONT
        document.stack { |stack| stack.table([{a: "b"}], header: {italic: true}, cell: {font: "Body"}) }
      end
    end
    assert_includes header.message, "registered without bold_italic"
    assert_includes header.message, "; or header: {weight: :normal, italic: false}"
  end

  # Its own regular, as in Prawn: a family without one takes the style of the document around.
  def test_a_family_without_a_regular_takes_the_documents_style
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    pdf = Prawn::Document.new do
      font_families["BoldOnly"] = {bold: BOLD_FONT}
      font "Times-Roman", style: :bold
      gamba { |document| document.stack { |stack| stack.table([{sku: "SKU1"}], cell: {font: "BoldOnly"}) } }
    end

    assert_equal ["DejaVuSans-Bold"], glyphs(pdf.render).map { _1[1] }.uniq
  end

  def test_a_registered_font_can_turn_its_features_off
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)
    native = Gamba.document do |document|
      document.register_font "DejaVu", normal: FONT, features: []
      document.text "AVATAR office", font: "DejaVu"
    end
    prawn = Prawn::Document.new do
      font_families.update("DejaVu" => {normal: FONT})
      font("DejaVu") { text "AVATAR office" }
    end

    assert_equal glyphs(prawn.render), glyphs(native.to_s)
  end

  private

  def uncompressed(pdf)
    Tempfile.create(["native", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.flush
      Open3.capture2("qpdf", "--qdf", "--object-streams=disable", file.path, "-").first
    end
  end

  def lines(pdf)
    glyphs(pdf).group_by(&:last).sort_by { |y, _glyphs| y }.map { |_y, line| line.map(&:first).join }
  end

  def without_m_in_truetype_fonts
    truetype = Prawn::Fonts::TTF
    truetype.alias_method :glyph_present_with_m?, :glyph_present?
    truetype.alias_method :glyphs_present_with_m?, :glyphs_present?
    truetype.define_method(:glyph_present?) { |character| character != "M" && glyph_present_with_m?(character) }
    truetype.define_method(:glyphs_present?) { |text| !text.include?("M") && glyphs_present_with_m?(text) }
    yield
  ensure
    truetype.alias_method :glyph_present?, :glyph_present_with_m?
    truetype.alias_method :glyphs_present?, :glyphs_present_with_m?
    truetype.remove_method :glyph_present_with_m?, :glyphs_present_with_m?
  end

  def glyphs(pdf)
    Tempfile.create(["native", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.flush
      Oracle.text_layout(file.path).flat_map(&:glyphs)
    end
  end
end
