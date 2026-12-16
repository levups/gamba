# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# Prawn's inline format read into spans: text written with tags, legal notes kept in translations, draws as Prawn
# draws it.
class NativeInlineFormatTest < Minitest::Test
  MARKUP = "Sold by <b>Alice</b>, <i>shipped</i> by <strong><em>Bob</em></strong>.\n" \
    "Terms at <a href=\"https://example.com/terms\"><u>example.com/terms</u></a>, " \
    "<color rgb=\"cc0000\">due today</color>, <font size=\"8\">in euros</font>, <link href=\"https://example.com\">here</link>."

  def test_a_text_with_tags_draws_as_prawn_draws_its_inline_format
    [{}, {size: 9, color: "333333"}].each do |attributes|
      native = Gamba.document(margin: 36) { _1.text MARKUP, inline_format: true, **attributes }
      prawn = Prawn::Document.new(margin: 36) { _1.text MARKUP, inline_format: true, **attributes }

      differences = Gamba::PdfCheck.page_differences(prawn.render, native.to_s)

      assert_empty differences, "#{attributes.inspect}: the pages differ:\n#{differences.join("\n")}"
      assert_equal %w[https://example.com/terms https://example.com], links(native.to_s)
    end
  end

  # As spans do, and HTML: Prawn's own inline format replaces the text's style with the tag's.
  def test_a_tag_adds_to_the_weight_and_slant_of_its_text
    document = Gamba.document { _1.text "Alice <i>Bob</i>", inline_format: true, weight: :bold }
    font_by_character = Gamba::PdfCheck.text_layout(document.to_s).first.glyphs.to_h { |glyph| [glyph[0], glyph[1]] }

    assert_equal "Helvetica-Bold", font_by_character["A"]
    assert_equal "Helvetica-BoldOblique", font_by_character["B"]
  end

  def test_a_style_reads_the_tags_of_its_texts
    native = Gamba.document(margin: 36) do |document|
      document.style :legal, size: 8, inline_format: true
      document.text "Sold by <b>Alice</b>", style: :legal
    end
    prawn = Prawn::Document.new(margin: 36) { text "Sold by <b>Alice</b>", size: 8, inline_format: true }

    assert_empty Gamba::PdfCheck.page_differences(prawn.render, native.to_s)
  end

  def test_a_tag_no_span_holds_raises_instead_of_being_drawn_plain
    {
      "H<sub>2</sub>O" => ":subscript has none, in \"2\"",
      "<strikethrough>was</strikethrough> is" => ":strikethrough has none, in \"was\"",
      "<link anchor=\"terms\">terms</link>" => ":anchor has none, in \"terms\""
    }.each do |markup, ending|
      error = assert_raises(ArgumentError, markup) { Gamba.document { _1.text markup, inline_format: true } }

      assert_equal "inline_format: true turns <b>, <i>, <u>, <color>, <font> and <link> into spans: #{ending}", error.message
    end
  end

  def test_an_empty_text_draws_nothing_as_prawn
    native = Gamba.document(margin: 36) { |document| document.text "", inline_format: true }.tap { _1.text "Below" }
    prawn = Prawn::Document.new(margin: 36) { |pdf| pdf.text "", inline_format: true }.tap { _1.text "Below" }

    assert_empty Gamba::PdfCheck.page_differences(prawn.render, native.to_s)
  end

  def test_spans_are_not_read_for_tags
    error = assert_raises(ArgumentError) { Gamba.document { _1.text ["<b>Alice</b>"], inline_format: true } }

    assert_equal "inline_format: true reads the tags of a String, not of Array: give spans as they are", error.message
  end

  # User text inside markup, escaped with Gamba.escape_markup, is drawn as typed, references and tags included.
  def test_escaped_user_text_is_drawn_as_typed
    comment = %(Alice's "cable" <2 m> & plug &amp; <b>)
    markup = "Note: <b>#{Gamba.escape_markup(comment)}</b>"
    native = Gamba.document { _1.text markup, inline_format: true }.to_s
    prawn = Prawn::Document.new { text markup, inline_format: true }.render

    [native, prawn].each do |pdf|
      drawn = Gamba::PdfCheck.text_layout(pdf).first.glyphs.map(&:first).join

      assert_equal "Note: #{comment}".delete(" "), drawn.delete(" ")
    end
    assert_equal "42", Gamba.escape_markup(42)
  end

  def test_escaping_text_with_bytes_its_encoding_lacks_raises_as_drawing_it_does
    assert_raises(Prawn::Errors::IncompatibleStringEncoding) { Gamba.escape_markup("caf\xE9") }
  end

  private

  # The URIs the first page links to, in drawing order.
  def links(pdf)
    reader = PDF::Core::Reader.new(pdf)
    _, page = reader.pages.first
    Array(reader.resolve(page[:Annots])).map { reader.resolve(reader.resolve(_1)[:A])[:URI].to_s }
  end
end
