# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# A row whose containers are drawn as high as the row, as CSS's align-items: stretch: a price box beside a label
# that wraps.
class NativeRowStretchTest < Minitest::Test
  LABEL = "Alice ships the order today, the invoice follows by mail, Bob signs for it"

  def test_each_container_of_a_stretched_row_is_as_high_as_the_row
    row_height = 3 * Prawn::Document.new.font.height
    stretched = price_row(valign: :stretch)
    told = price_row(price_height: row_height)

    assert_operator Gamba::PdfCheck.text_lines(stretched).first.size, :>=, 3
    differences = Gamba::PdfCheck.page_differences(told, stretched)

    assert_empty differences, "the pages differ:\n#{differences.join("\n")}"
  end

  def test_a_stretched_container_aligns_its_content_in_the_row_height
    stretched = Gamba.document(margin: 36) do |document|
      document.row(valign: :stretch) do |row|
        row.text LABEL, width: 200
        row.stack(valign: :center, background: "cccccc") { _1.text "12 €" }
      end
    end
    told = Gamba.document(margin: 36) do |document|
      document.row do |row|
        row.text LABEL, width: 200
        row.stack(height: 3 * Prawn::Document.new.font.height, valign: :center, background: "cccccc") { _1.text "12 €" }
      end
    end

    assert_empty Gamba::PdfCheck.page_differences(told.to_s, stretched.to_s)
  end

  def test_only_a_row_stretches_its_children
    error = assert_raises(ArgumentError) { Gamba.document { _1.stack(valign: :stretch) { nil } } }

    assert_equal "valign is :stretch: accepted alignments are :top, :center, :bottom", error.message
  end

  private

  def price_row(valign: :top, price_height: nil)
    Gamba.document(margin: 36) do |document|
      document.row(valign:) do |row|
        row.text LABEL, width: 200
        row.stack(height: price_height, background: "000080", padding: [0, 4]) { _1.text "12 €", color: "ffffff", align: :right }
      end
      document.text "Below"
    end.to_s
  end
end
