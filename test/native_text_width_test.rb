# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# The width a text takes, measured as it would be drawn: through the document's styles, fonts and their features.
class NativeTextWidthTest < Minitest::Test
  DEJAVU = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")
  DEJAVU_BOLD = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans-Bold.ttf")

  def test_a_text_is_as_wide_as_prawn_measures_it_in_its_style
    skip CORPUS_MISSING_MESSAGE unless File.exist?(DEJAVU)

    document = Gamba.document
    document.register_font "DejaVu", normal: DEJAVU, bold: DEJAVU_BOLD, features: []
    document.style :title, font: "DejaVu", size: 18, weight: :bold
    prawn = Prawn::Document.new
    prawn.font_families.update("DejaVu" => {normal: DEJAVU, bold: DEJAVU_BOLD})

    assert_in_delta prawn.width_of("Alice and Bob", size: 12), document.text_width("Alice and Bob"), 0.0001
    prawn.font("DejaVu") do
      assert_in_delta prawn.width_of("Alice and Bob", size: 18, style: :bold), document.text_width("Alice and Bob", style: :title), 0.0001
    end
  end

  def test_a_text_of_lines_is_as_wide_as_its_widest_and_spans_count_at_their_own_size
    document = Gamba.document
    prawn = Prawn::Document.new

    assert_in_delta prawn.width_of("Alice ships"), document.text_width("Bob\nAlice ships\nIt"), 0.0001
    assert_in_delta prawn.width_of("Alice ", size: 20) + prawn.width_of("Bob"), document.text_width([{text: "Alice ", size: 20}, "Bob"]), 0.0001
  end

  def test_an_unknown_attribute_raises_as_for_a_text
    error = assert_raises(ArgumentError) { Gamba.document.text_width("Alice", sise: 12) }

    assert_match(/\Aunknown option :sise \(did you mean :size\?\)/, error.message)
  end
end
