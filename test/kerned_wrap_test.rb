# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# A word wider than its box is broken between its letters, measured one at a time but drawn kerned: in Helvetica at
# 10 pt, "nary" is 19.45 pt letter by letter and 19.75 pt kerned, "ry" kerned apart.
class KernedWrapTest < Minitest::Test
  def test_a_word_broken_between_letters_fits_its_box_kerned
    assert_equal "nar\ny", printed("nary", width: 19.6)
    assert_equal "ordi\nnar\ny", printed("ordinary", width: 19.6)
  end

  def test_a_syllable_broken_between_letters_fits_its_box_kerned
    assert_equal %w[nar y], printed("ordinary", width: 19.6, hyphenate: "en").lines.last(2).map(&:chomp)
  end

  def test_letters_fitting_kerned_stay_on_their_line
    assert_equal "nary", printed("nary", width: 19.75)
    assert_equal "nary", printed("nary", width: 19.6, kerning: false)
  end

  # Drawn reversed, "nary" is "yran", 19.35 pt kerned; "ytrx" puts "rt" side by side, kerned apart.
  def test_right_to_left_letters_are_measured_kerned_as_drawn_reversed
    assert_equal "nary", printed("nary", width: 19.6, direction: :rtl)

    lines = printed("ytrx" * 6, width: 60, direction: :rtl).lines.map(&:chomp)

    assert_equal "ytrx" * 6, lines.join
    lines.each { assert_operator Prawn::Document.new.width_of(_1.reverse, size: 10, kerning: true), :<=, 60, _1 }
  end

  def test_letters_kerned_closer_break_where_measured_one_at_a_time
    width = Prawn::Document.new.width_of("AVAV", size: 10)

    assert_equal "AVAV\nAV", printed("AVAVAV", width:)
  end

  private

  def printed(text, **options)
    document = Prawn::Document.new
    box = Prawn::Text::Box.new(text, document:, at: [0, 100], height: 100, size: 10, **options)
    box.render(dry_run: true)
    box.text
  end
end
