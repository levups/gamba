# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# A box given a min_height is as high as told, its content aligned in it, until its content needs more: it grows then,
# as CSS's min-height.
class NativeMinHeightTest < Minitest::Test
  SHORT = "Alice"
  LONG = "Alice ships the order today, the invoice follows by mail. " * 12

  def test_a_box_shorter_than_its_min_height_is_drawn_as_one_given_that_height
    %i[stack row].product(%i[top center bottom]).each do |kind, valign|
      at_least = band(kind, SHORT, min_height: 40, valign:)
      exactly = band(kind, SHORT, height: 40, valign:)

      assert_same_pages exactly, at_least, "#{kind}, #{valign}"
    end
  end

  def test_a_box_taller_than_its_min_height_grows_with_its_content
    %i[stack row].each do |kind|
      at_least = band(kind, LONG, min_height: 10, valign: :center)
      unbounded = band(kind, LONG)

      assert_same_pages unbounded, at_least, kind
    end
  end

  def test_a_box_taller_than_a_page_breaks_as_any_stack
    lines = Array.new(80) { "Line #{_1 + 1}" }
    document = Gamba.document(margin: 36) { |yielded| yielded.stack(min_height: 20) { |stack| lines.each { stack.text _1 } } }

    pages = Gamba::PdfCheck.text_lines(document.to_s)

    assert_equal 2, pages.size
    assert_equal lines, pages.flatten
  end

  def test_a_min_height_is_a_height_in_points_and_excludes_a_height
    {
      {min_height: 0} => "min_height is 0: give a height in points, above 0",
      {min_height: 40, height: 40} => "height and min_height exclude each other: a box keeps its height, or grows past its least one"
    }.each do |options, message|
      error = assert_raises(ArgumentError, options.inspect) { Gamba.document { _1.stack(**options) { nil } } }

      assert_equal message, error.message, options.inspect
    end
  end

  private

  def band(kind, words, **options)
    Gamba.document(margin: 36) do |document|
      document.text "Above"
      document.public_send(kind, background: "dddddd", padding: 4, **options) { _1.text words }
      document.text "Below"
    end.to_s
  end

  def assert_same_pages(expected, actual, message = nil)
    differences = Gamba::PdfCheck.page_differences(expected, actual)

    assert_empty differences, "#{message}: the pages differ:\n#{differences.join("\n")}"
  end
end
