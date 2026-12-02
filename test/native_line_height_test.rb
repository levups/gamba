# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# A line height told as CSS does, a ratio of the size: the pitch from one baseline to the next, whatever the font.
class NativeLineHeightTest < Minitest::Test
  WORDS = "Alice ships the order today, the invoice follows by mail. " * 6

  def test_a_line_height_is_the_pitch_of_the_lines_at_the_text_size
    [[10, :normal], [14, :bold]].each do |size, weight|
      native = Gamba.document(margin: 36) do |document|
        document.text WORDS, size:, weight:, line_height: 1.6
        document.text "Bob"
      end
      prawn = Prawn::Document.new(margin: 36) do |pdf|
        leading = 1.6 * size - pdf.find_font("Helvetica", style: weight).height_at(size)
        pdf.text(WORDS, size:, style: weight, leading:)
        pdf.text "Bob"
      end

      assert_same_pages prawn.render, native.to_s, "#{size} pt, #{weight}"
    end
  end

  def test_a_style_gives_its_line_height_to_each_text_at_its_own_size
    native = Gamba.document(margin: 36) do |document|
      document.style :body, line_height: 1.5
      document.text WORDS, style: :body, size: 8
      document.text WORDS, style: :body, size: 16
    end
    prawn = Prawn::Document.new(margin: 36) do |pdf|
      [8, 16].each { |size| pdf.text WORDS, size:, leading: 1.5 * size - pdf.font.height_at(size) }
    end

    assert_same_pages prawn.render, native.to_s
  end

  def test_the_pitch_a_call_tells_wins_over_the_one_its_style_tells
    styled = Gamba.document(margin: 36) do |document|
      document.style :default, line_height: 1.6
      document.text WORDS, leading: 4
    end
    plain = Gamba.document(margin: 36) { |document| document.text WORDS, leading: 4 }

    assert_empty Gamba::PdfCheck.page_differences(plain.to_s, styled.to_s)
  end

  def test_a_text_that_shrinks_to_one_line_takes_its_line_height_at_the_size_it_shrank_to
    words = "Alice ships the order today, Bob signs\nThe invoice follows by mail"
    shrunk, sized = [{size: 20, overflow: :shrink_to_line, min_size: 8}, {size: shrunk_size(words, 20)}].map do |attributes|
      Gamba.document(margin: 36) { |document| document.row { _1.text words, width: 200, line_height: 1.5, **attributes } }.to_s
    end

    assert_empty Gamba::PdfCheck.page_differences(sized, shrunk)
  end

  def test_a_line_height_raises_when_it_is_no_ratio_or_the_pitch_is_told_twice
    {
      {line_height: 0} => "line_height is 0: give a ratio of the size, above 0, such as 1.4",
      {line_height: "1.4"} => "line_height is \"1.4\": give a ratio of the size, above 0, such as 1.4",
      {line_height: 1.4, leading: 2} => "line_height and leading exclude each other: the line pitch is told once",
      {line_height: 1.4, overflow: :shrink_to_fit} => "line_height is a ratio of the text's size, which overflow: :shrink_to_fit changes: give leading instead"
    }.each do |attributes, message|
      error = assert_raises(ArgumentError, attributes.inspect) { Gamba.document { _1.text "Alice", **attributes } }

      assert_equal message, error.message, attributes.inspect
    end
  end

  private

  # Half a point at a time, until its widest line holds in 200 pt: as the text box measures it, kerned.
  def shrunk_size(words, size)
    pdf = Prawn::Document.new
    size -= 0.5 while words.lines.map(&:chomp).any? { pdf.width_of(_1, size:, kerning: true) > 200 }
    size
  end

  def assert_same_pages(expected, actual, message = nil)
    differences = Gamba::PdfCheck.page_differences(expected, actual)

    assert_empty differences, "#{message}: the pages differ:\n#{differences.join("\n")}"
  end
end
