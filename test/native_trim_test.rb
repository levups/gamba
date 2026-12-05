# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# Texts trimmed to their capitals, from their top on the first line to the baseline of the last, so that a box
# centres what the eye sees: capitals have no descender, and Prawn's centring leaves them low.
class NativeTrimTest < Minitest::Test
  BAND_HEIGHT = 40
  # Its capitals stop 5 pt below its ascender at 20 pt, where Helvetica's reach it.
  FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/Bodoni-Book.otf")

  def test_a_trimmed_text_is_centred_on_its_capitals_in_a_box_given_a_height
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    [["Helvetica", nil], ["Bodoni", FONT]].product([["ALICE AND BOB", 1], ["ALICE AND BOB SHIP THE ORDER TODAY, THE INVOICE FOLLOWS", 2]]).each do |(family, file), (words, lines)|
      native = Gamba.document(margin: 36) do |document|
        document.register_font family, normal: file, features: [] if file
        document.stack(height: BAND_HEIGHT, valign: :center) { _1.text words, font: family, size: 20, trim: :cap }
      end
      prawn = Prawn::Document.new(margin: 36) do |pdf|
        pdf.font_families.update(family => {normal: file}) if file
        pdf.font(family, size: 20) do
          trimmed_height = pdf.font.capital_height + (lines - 1) * pdf.font.height
          first_baseline = pdf.bounds.top - (BAND_HEIGHT - trimmed_height) / 2 - pdf.font.capital_height
          pdf.text_box words, at: [0, first_baseline + pdf.font.ascender], width: pdf.bounds.width
        end
      end

      assert_same_pages prawn.render, native.to_s, "#{family}, #{lines} line(s)"
    end
  end

  # The capitals of the first span, at its own size, are what the box centres.
  def test_a_trimmed_text_of_spans_is_centred_on_the_capitals_of_its_first_span
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    native = Gamba.document(margin: 36) do |document|
      document.register_font "Bodoni", normal: FONT, features: []
      document.stack(height: BAND_HEIGHT, valign: :center) do |band|
        band.text [{text: "ALICE", size: 30}, " AND BOB"], font: "Bodoni", size: 20, trim: :cap
      end
    end
    prawn = Prawn::Document.new(margin: 36) do |pdf|
      pdf.font_families.update("Bodoni" => {normal: FONT})
      pdf.font("Bodoni", size: 30) do
        first_baseline = pdf.bounds.top - (BAND_HEIGHT - pdf.font.capital_height) / 2 - pdf.font.capital_height
        pdf.formatted_text_box [{text: "ALICE", size: 30}, {text: " AND BOB", size: 20}], at: [0, first_baseline + pdf.font.ascender], width: pdf.bounds.width
      end
    end

    assert_same_pages prawn.render, native.to_s, "spans"
  end

  def test_a_trimmed_text_is_as_high_as_its_capitals_on_the_page_and_moves_whole_to_the_next
    cursors = []
    document = Gamba.document(margin: 36) do |yielded|
      yielded.text "ALICE", size: 20, trim: :cap
      cursors << yielded.prawn.cursor
      yielded.prawn.move_cursor_to 5
      yielded.text "BOB", size: 20, trim: :cap
      cursors << yielded.prawn.cursor
    end
    capital_height = Prawn::Document.new.then { |pdf| pdf.font("Helvetica", size: 20).capital_height }

    assert_in_delta 720 - capital_height, cursors.first, 0.001
    assert_in_delta 720 - capital_height, cursors.last, 0.001
    assert_equal 2, document.prawn.page_count
  end

  # A rule beside it: the row is as high as the capitals, not as the line.
  def test_a_trimmed_text_makes_a_row_as_high_as_its_capitals
    rule_tops = []
    Gamba.document(margin: 36) do |document|
      document.row(gap: 10) do |row|
        row.stack(height: 1, background: "000000") {}
        row.text "PRICES", size: 20, trim: :cap, width: 80
      end
      rule_tops << document.prawn.cursor
    end
    capital_height = Prawn::Document.new.then { |pdf| pdf.font("Helvetica", size: 20).capital_height }

    assert_in_delta 720 - capital_height, rule_tops.first, 0.001
  end

  def test_wrong_trims_raise
    assert_equal "trim is :x: accepted trims are :cap", assert_raises(ArgumentError) { Gamba.document { _1.text "A", trim: :x } }.message
    message = assert_raises(ArgumentError) do
      Gamba.document { |document| document.stack(height: 10) { _1.text "A", trim: :cap, overflow: :shrink_to_fit } }
    end.message

    assert_equal "trim: :cap measures a text at one size: it cannot shrink to fit a height, give overflow: :shrink_to_line", message
  end

  private

  def assert_same_pages(expected, actual, message)
    differences = Gamba::PdfCheck.page_differences(expected, actual)

    assert_empty differences, "#{message}: the pages differ:\n#{differences.join("\n")}"
  end
end
