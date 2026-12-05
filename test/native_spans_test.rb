# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# Texts made of spans: words of another size, weight, slant, colour or font in one paragraph, drawn as Prawn draws
# the same words in inline format.
class NativeSpansTest < Minitest::Test
  LABEL_SIZE = [288, 432].freeze
  # Zones of a shelf label, as markup and as spans: a small word, then a large bold number.
  ZONES = [
    ["<font size='10'>WAREHOUSE MAIN</font>", [{text: "WAREHOUSE MAIN", size: 10}]],
    ["<font size='10'>LANE</font> <font size='20'><b>12</b></font>", [{text: "LANE", size: 10}, " ", {text: "12", size: 20, weight: :bold}]],
    ["<font size='10'>LEVEL</font> <font size='45'><b>3</b></font>", [{text: "LEVEL", size: 10}, " ", {text: "3", size: 45, weight: :bold}]],
    ["STORAGE BOX OF <b>ALICE AND BOB</b>, " + ("CABLES AND ADAPTERS " * 6), ["STORAGE BOX OF ", {text: "ALICE AND BOB", weight: :bold}, ", " + ("CABLES AND ADAPTERS " * 6)]]
  ].freeze
  PARAGRAPH = [
    ["Alice ships the order ", "Alice ships the order "],
    ["<b>today</b>", {text: "today", weight: :bold}],
    [", Bob signs for it ", ", Bob signs for it "],
    ["<i>tomorrow</i>", {text: "tomorrow", italic: true}],
    [" at the ", " at the "],
    ["<color rgb='CC0000'><b><i>front desk</i></b></color>", {text: "front desk", weight: :bold, italic: true, color: "CC0000"}],
    [", and the invoice follows ", ", and the invoice follows "],
    ["<font size='18'>by mail</font>", {text: "by mail", size: 18}],
    [". ", ". "]
  ].freeze

  def test_spans_in_zones_given_a_height_draw_what_prawn_inline_format_draws_in_bounding_boxes
    prawn = Prawn::Document.new(page_size: LABEL_SIZE, margin: 0) do |pdf|
      pdf.define_grid(columns: 1, rows: 4, gutter: 0)
      ZONES.each_with_index do |(markup, _spans), row|
        pdf.grid(row, 0).bounding_box do
          pdf.stroke_bounds
          pdf.text markup, inline_format: true, overflow: :shrink_to_fit, size: 25, align: :center, valign: :center
        end
      end
    end
    native = Gamba.document(page_size: LABEL_SIZE, margin: 0) do |document|
      ZONES.each do |_markup, spans|
        document.stack(height: LABEL_SIZE.last / 4.0, valign: :center, border_width: 1) do |zone|
          zone.text spans, size: 25, align: :center, overflow: :shrink_to_fit
        end
      end
    end

    assert_same_text prawn.render, native.to_s
    sizes = Oracle.text_layout(native.to_s).first.glyphs.to_h { [_1[0], _1[2]] }

    assert_equal 20, sizes["2"], "a span given a size keeps it"
    assert_operator sizes["D"], :<, 25, "the spans without a size shrink with the text"
  end

  def test_a_paragraph_of_spans_breaks_across_pages_as_prawn_inline_format_does
    markup = PARAGRAPH.map(&:first).join * 12
    spans = PARAGRAPH.map(&:last) * 12
    prawn = Prawn::Document.new(page_size: [300, 200], margin: 36) { text markup, inline_format: true, size: 12, leading: 2 }.render
    native = Gamba.document(page_size: [300, 200], margin: 36) do |document|
      document.text spans, size: 12, leading: 2, widows: 1, orphans: 1
    end.to_s

    assert_operator Oracle.text_layout(prawn).size, :>, 1
    assert_same_text prawn, native
  end

  def test_a_span_drops_the_weight_and_the_slant_of_its_text
    prawn = Prawn::Document.new(margin: 36) { text "<b><i>Alice </i></b><i>and</i><b><i> Bob</i></b>", inline_format: true }.render
    native = Gamba.document(margin: 36) do |document|
      document.text ["Alice ", {text: "and", weight: :normal}, " Bob"], weight: :bold, italic: true
    end.to_s

    assert_same_text prawn, native
  end

  def test_spans_take_a_registered_font_and_the_colour_of_their_text
    prawn = Prawn::Document.new(margin: 36) do
      font_families.update("Serif" => {normal: "Times-Roman", bold: "Times-Bold"})
      text "<color rgb='0000CC'>Alice and </color><color rgb='0000CC'><font name='Serif'><b>Bob</b></font></color>", inline_format: true
    end.render
    native = Gamba.document(margin: 36) do |document|
      document.register_font "Serif", normal: "Times-Roman", bold: "Times-Bold"
      document.text ["Alice and ", {text: "Bob", font: "Serif", weight: :bold}], color: "0000CC"
    end.to_s

    assert_same_text prawn, native
  end

  def test_a_span_links_and_underlines_its_words_as_prawn_inline_format_does
    markup = "Terms of sale on <link href='https://example.com/terms'><u>example.com/terms</u></link>, call <b><link href='tel:+33100000000'>+33 1 00 00 00 00</link></b>"
    spans = [
      "Terms of sale on ",
      {text: "example.com/terms", link: "https://example.com/terms", underline: true},
      ", call ",
      {text: "+33 1 00 00 00 00", link: "tel:+33100000000", weight: :bold}
    ]
    prawn = Prawn::Document.new(margin: 36) { text markup, inline_format: true }.render
    native = Gamba.document(margin: 36) { _1.text spans }.to_s

    assert_same_text prawn, native
    assert_equal links(prawn), links(native)
    assert_equal ["https://example.com/terms", "tel:+33100000000"], links(native)
  end

  def test_wrong_spans_raise
    {
      "the spans are empty: give at least one, a String or a Hash with text:" => [],
      "a span is 12: give a String, or a Hash with text: and the attributes it changes" => ["Lane ", 12],
      "a span is #{{size: 20}.inspect}: give a String, or a Hash with text: and the attributes it changes" => [{size: 20}],
      "unknown option :leading: accepted options are :text, :font, :size, :weight, :italic, :color, :link, :underline" => [{text: "A", leading: 2}],
      "link is nil: give the URI the words open, such as \"https://example.com\"" => [{text: "A", link: nil}],
      "underline is \"yes\": give true or false" => [{text: "A", underline: "yes"}],
      "weight is :heavy: accepted weights are :normal, :bold" => [{text: "A", weight: :heavy}]
    }.each do |message, spans|
      assert_equal message, assert_raises(ArgumentError) { Gamba.document { _1.text spans } }.message
    end
    error = assert_raises(ArgumentError) do
      Gamba.document do |document|
        document.register_font "Plain", normal: "Times-Roman"
        document.text ["A ", {text: "B", font: "Plain", weight: :bold}]
      end
    end

    assert_match(/"Plain" is registered without bold/, error.message)
  end

  private

  # The URIs the first page links to, in drawing order.
  def links(pdf)
    reader = PDF::Core::Reader.new(pdf)
    _, page = reader.pages.first
    Array(reader.resolve(page[:Annots])).map { reader.resolve(reader.resolve(_1)[:A])[:URI].to_s }
  end

  # The same glyphs at the same places and sizes, and the same pixels.
  def assert_same_text(expected, actual)
    differences = Gamba::PdfCheck.page_differences(expected, actual)

    assert_empty differences, "the pages differ:\n#{differences.join("\n")}"
  end
end
