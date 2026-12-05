# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# As CSS's text-wrap: balance, a heading wraps in as many lines as it would, about as wide as one another.
class NativeBalancedWrapTest < Minitest::Test
  WORDS = "Unit price excluding all taxes and fees"
  WIDTH = 150

  def test_a_balanced_text_takes_as_many_lines_as_wrapped_and_evens_their_widths
    greedy = lines(WORDS)
    balanced = lines(WORDS, wrap: :balance)

    assert_equal greedy.size, balanced.size
    assert_operator spread(balanced), :<, spread(greedy) / 3
    assert_equal WORDS.split, balanced.flat_map(&:split)
  end

  def test_a_balanced_text_keeps_its_alignment_in_its_whole_box
    {left: 36, right: 36 + WIDTH, center: 36 + WIDTH / 2.0}.each do |align, edge|
      document = Gamba.document(margin: 36) { |yielded| yielded.row { _1.text WORDS, width: WIDTH, wrap: :balance, align: } }
      pdf = document.to_s
      lefts = Gamba::PdfCheck.text_layout(pdf).first.glyphs.group_by { _1[4] }.sort_by(&:first).map { |_y, line| line.map { _1[3] }.min }
      rights = lefts.zip(Gamba::PdfCheck.text_lines(pdf).first).map { |left, line| left + Prawn::Document.new.width_of(line) }
      middles = lefts.zip(rights).map { (_1 + _2) / 2 }

      position = {left: lefts, right: rights, center: middles}.fetch(align)
      position.each { assert_in_delta edge, _1, 1, "#{align}: #{position.inspect}" }
    end
  end

  def test_a_text_on_one_line_is_left_as_it_is
    words = "Unit price"
    balanced = Gamba.document(margin: 36) { |document| document.row { _1.text words, width: WIDTH, wrap: :balance, align: :right } }
    plain = Gamba.document(margin: 36) { |document| document.row { _1.text words, width: WIDTH, align: :right } }

    assert_empty Gamba::PdfCheck.page_differences(plain.to_s, balanced.to_s)
  end

  def test_an_unknown_wrap_raises
    error = assert_raises(ArgumentError) { Gamba.document { _1.text "Alice", wrap: :balanced } }

    assert_equal "wrap is :balanced (did you mean :balance?): accepted wraps are :balance", error.message
  end

  private

  def lines(words, **attributes)
    document = Gamba.document(margin: 36) { |yielded| yielded.row { _1.text words, width: WIDTH, **attributes } }
    Gamba::PdfCheck.text_lines(document.to_s).first
  end

  def spread(lines)
    widths = lines.map { Prawn::Document.new.width_of(_1) }
    widths.max - widths.min
  end
end
