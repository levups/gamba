# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# A title that shrinks until it holds on one line, half a point at a time as Prawn's shrink_to_fit, down to its least
# size, where it wraps: no height to give, as the width alone decides.
class NativeShrinkToLineTest < Minitest::Test
  WIDTH = 200

  def test_a_text_shrinks_until_it_holds_on_one_line
    ["ALICE", "ALICE AND BOB SHIP TODAY", "ALICE AND BOB SHIP THE ORDER"].each do |words|
      native = Gamba.document(margin: 36) do |document|
        document.row { _1.text words, size: 20, weight: :bold, overflow: :shrink_to_line, min_size: 8, width: WIDTH }
        document.text "Below"
      end
      prawn = Prawn::Document.new(margin: 36) do |pdf|
        size = 20
        size -= 0.5 while size > 8 && pdf.width_of(words, size:, style: :bold, kerning: true) > WIDTH
        pdf.bounding_box([0, pdf.cursor], width: WIDTH) { pdf.text words, size:, style: :bold }
        pdf.text "Below"
      end

      assert_same_pages prawn.render, native.to_s, words
    end
  end

  def test_a_text_trimmed_to_its_capitals_measures_them_at_the_size_it_shrank_to
    words = "ALICE AND BOB SHIP TODAY"
    size = 20
    size -= 0.5 while Prawn::Document.new.width_of(words, size:, style: :bold, kerning: true) > WIDTH
    shrunk, sized = [{size: 20, overflow: :shrink_to_line}, {size:}].map do |attributes|
      Gamba.document(margin: 36) do |document|
        document.stack(height: 40, valign: :center, background: "dddddd") do |band|
          band.row { _1.text words, weight: :bold, trim: :cap, width: WIDTH, **attributes }
        end
      end.to_s
    end

    assert_same_pages sized, shrunk, "#{size} pt"
  end

  def test_a_text_too_long_for_one_line_at_its_least_size_wraps_at_that_size
    words = "Alice and Bob ship the order today, the invoice follows by mail"
    document = Gamba.document(margin: 36) { |yielded| yielded.row { _1.text words, size: 20, overflow: :shrink_to_line, min_size: 9, width: WIDTH } }

    glyphs = Gamba::PdfCheck.text_layout(document.to_s).first.glyphs

    assert_equal [9.0], glyphs.map { _1[2] }.uniq
    assert_operator Gamba::PdfCheck.text_lines(document.to_s).first.size, :>, 1
  end

  def test_a_text_of_lines_shrinks_until_none_wraps
    document = Gamba.document(margin: 36) do |yielded|
      yielded.row { _1.text "ALICE\nALICE AND BOB SHIP TODAY", size: 20, overflow: :shrink_to_line, width: WIDTH }
    end

    assert_equal ["ALICE", "ALICE AND BOB SHIP TODAY"], Gamba::PdfCheck.text_lines(document.to_s).first
  end

  private

  def assert_same_pages(expected, actual, message)
    differences = Gamba::PdfCheck.page_differences(expected, actual)

    assert_empty differences, "#{message}: the pages differ:\n#{differences.join("\n")}"
  end
end
