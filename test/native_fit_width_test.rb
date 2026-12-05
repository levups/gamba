# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# A text as wide as its words, as CSS's max-content: what is left of a row goes to the other children.
class NativeFitWidthTest < Minitest::Test
  DEJAVU = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")

  def test_a_text_as_wide_as_its_words_leaves_the_rest_of_the_row_to_the_others
    native = Gamba.document(margin: 36) do |document|
      document.row(gap: 10) do |row|
        row.stack(height: 12, background: "000000") { nil }
        row.text "Alice and Bob", size: 14, weight: :bold, width: :fit
        row.stack(height: 12, background: "000000") { nil }
      end
    end
    prawn = Prawn::Document.new(margin: 36) do |pdf|
      text_width = pdf.width_of("Alice and Bob", size: 14, style: :bold)
      rule_width = (pdf.bounds.width - text_width - 20) / 2
      pdf.fill_color "000000"
      pdf.fill_rectangle [0, pdf.cursor], rule_width, 12
      pdf.fill_rectangle [rule_width + 20 + text_width, pdf.cursor], rule_width, 12
      pdf.text_box "Alice and Bob", at: [rule_width + 10, pdf.cursor], width: text_width, size: 14, style: :bold
    end

    differences = Gamba::PdfCheck.page_differences(prawn.render, native.to_s)

    assert_empty differences, "the pages differ:\n#{differences.join("\n")}"
  end

  # Its words' widths summed one by one, as the line wrap does, can exceed the width of the whole line: rounding, and
  # kerning between a word and the space after it.
  def test_a_text_as_wide_as_its_words_holds_on_one_line_whatever_its_size_and_font
    skip CORPUS_MISSING_MESSAGE unless File.exist?(DEJAVU)

    texts = ["Alice", "Bob ships the order", "WAREHOUSE B", "1 234,56 €", "Invoice no. 2026-0042", "AV. TY WAVE"]
    [nil, "DejaVu"].product(texts, [7, 9.5, 11, 13.3, 26]).each do |font, words, size|
      document = Gamba.document(margin: 36) do |yielded|
        yielded.register_font "DejaVu", normal: DEJAVU
        yielded.row { _1.text words, font:, size:, width: :fit }
      end

      lines = Gamba::PdfCheck.text_lines(document.to_s).first

      assert_equal [words], lines, "#{words.inspect} at #{size} pt in #{font || "Helvetica"}"
    end
  end

  def test_a_text_wider_than_the_row_takes_what_the_others_leave_and_wraps
    document = Gamba.document(margin: 36) do |yielded|
      yielded.row do |row|
        row.text "Alice " * 40, width: :fit
        row.text "Bob", width: 100
      end
    end

    assert_operator Gamba::PdfCheck.text_lines(document.to_s).first.size, :>, 1
  end

  def test_only_a_text_is_as_wide_as_its_words
    message = assert_raises(ArgumentError) do
      Gamba.document { |document| document.row { _1.stack(width: :fit) { nil } } }
    end.message

    assert_equal "width is :fit: only a text is as wide as its words, a container takes a width in points", message
  end
end
