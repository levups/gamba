# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "gamba/prawn"

class CharacterSpacingTest < Minitest::Test
  TEXT = "Alice was beginning to get very tired of sitting by her sister on the bank, and of having nothing to do: " \
    "once or twice she had peeped into the book her sister was reading, but it had no pictures or conversations in it."
  LEFT = 50
  WIDTH = 200
  # pdftotext rounds the positions it prints.
  TOLERANCE = Gamba::PdfCheck::POSITION_TOLERANCE

  def setup
    skip "pdftotext is not installed" unless system("pdftotext", "-v", err: File::NULL)
  end

  def test_wrapped_lines_stay_inside_their_box_under_every_alignment
    [1, 1.5, -0.5].product(%i[left center right justify]).each do |spacing, align|
      words = words_of { text_box TEXT, at: [LEFT, 700], width: WIDTH, align:, character_spacing: spacing, size: 10 }

      assert_inside words, "character_spacing #{spacing}, align #{align}"
    end
  end

  def test_hyphenated_lines_stay_inside_their_box
    [1.5, -0.5].product(%i[left right]).each do |spacing, align|
      words = words_of { text_box TEXT, at: [LEFT, 700], width: 120, align:, character_spacing: spacing, size: 10, hyphenate: "en" }

      assert_inside words, "character_spacing #{spacing}, align #{align}", width: 120
    end
  end

  def test_lines_mixing_character_spacings_stay_inside_their_box
    %i[left right].each do |align|
      words = words_of do
        text_box "<font character_spacing='3'>#{TEXT.sub("by her sister", '\0</font>')}", at: [LEFT, 700], width: WIDTH, align:,
          character_spacing: 1, size: 10, inline_format: true
      end

      assert_inside words, "align #{align}"
    end
  end

  def test_a_word_broken_between_its_letters_stays_inside_its_box
    words = words_of { text_box "Alice" * 20, at: [LEFT, 700], width: WIDTH, character_spacing: 2, size: 10 }

    assert_operator words.size, :>, 1
    assert_inside words, "a word wider than its box"
  end

  private

  def assert_inside(words, message, width: WIDTH)
    refute_empty words, message
    assert_operator words.map(&:first).min, :>=, LEFT - TOLERANCE, message
    assert_operator words.map(&:last).max, :<=, LEFT + width + TOLERANCE, message
  end

  # Where the ink of each word starts and ends, without the spacing after its last letter.
  def words_of(&)
    pdf = Prawn::Document.new(margin: 0, &).render
    xml, status = Open3.capture2({"LANG" => "C.UTF-8"}, "pdftotext", "-bbox", "-", "-", stdin_data: pdf, binmode: true)
    assert_predicate status, :success?
    xml.scan(/<word xMin="([\d.]+)" yMin="[\d.]+" xMax="([\d.]+)"/).map { |x_min, x_max| [Float(x_min), Float(x_max)] }
  end
end
