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

  def test_lines_of_several_fragments_stay_inside_their_box
    text = TEXT.split(" ").each_with_index.map { |word, index| index.odd? ? "<b>#{word}</b>" : word }.join(" ")
    [-1, 1].product(%i[left right]).each do |spacing, align|
      words = words_of do
        text_box text, at: [LEFT, 700], width: WIDTH, align:, character_spacing: spacing, size: 10, inline_format: true
      end

      assert_inside words, "character_spacing #{spacing}, align #{align}"
    end
  end

  def test_a_line_of_several_fragments_fits_a_box_as_wide_as_its_fragments
    pdf = Prawn::Document.new
    pdf.character_spacing(2) do
      width = pdf.width_of("Alice ") + pdf.width_of("was", style: :bold) + pdf.width_of(" here")
      rest = pdf.formatted_text_box([{text: "Alice "}, {text: "was", styles: [:bold]}, {text: " here"}], at: [0, 700], width:, height: 14)

      assert_empty rest
    end
    text = "<font character_spacing='1'>of had</font> pictures sister sister"
    pdf.font_size(10)
    rest = pdf.text_box(text, at: [0, 700], width: pdf.width_of(text, inline_format: true), height: 13, inline_format: true)

    assert_empty rest, "a spaced fragment before an unspaced one"
  end

  def test_text_fits_a_box_as_wide_as_its_width_of
    pdf = Prawn::Document.new
    text = "had of into into bank"
    [0.1, 1, 2].each do |spacing|
      pdf.character_spacing(spacing) do
        rest = pdf.text_box(text, at: [0, 700], width: pdf.width_of(text, size: 9), height: 12, size: 9)

        assert_equal "", rest, "character_spacing #{spacing}"
      end
    end
  end

  def test_a_paragraph_justified_as_a_whole_stays_inside_its_box
    mixed = "<font character_spacing='3'>#{TEXT.sub("by her sister", '\0</font>')}"
    [[TEXT * 2, 1, {}], [TEXT * 2, 1.5, {hyphenate: "en"}], [mixed, 1, {inline_format: true}]].each do |text, spacing, options|
      words = words_of { text_box text, at: [LEFT, 700], width: WIDTH, align: :justify, justify: :paragraph, character_spacing: spacing, size: 10, **options }

      assert_inside words, "character_spacing #{spacing}, #{options}"
    end
  end

  def test_a_paragraph_justified_as_a_whole_fits_a_box_as_wide_as_its_last_line
    pdf = Prawn::Document.new
    line = "had of into into bank"
    [0.1, 1, 2].each do |spacing|
      pdf.character_spacing(spacing) do
        [line, "#{line} #{line}"].each do |text|
          box = Prawn::Text::Box.new(text, document: pdf, at: [0, 700], width: pdf.width_of(line, size: 9), size: 9, align: :justify, justify: :paragraph)
          box.render(dry_run: true)

          assert_equal text.scan(line), box.text.lines.map(&:chomp), "character_spacing #{spacing}"
        end
      end
    end
  end

  def test_hyphenated_lines_with_zero_width_spaces_stay_inside_their_box
    font_file = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")
    skip CORPUS_MISSING_MESSAGE unless File.exist?(font_file)

    text = TEXT.split(" ").join(" ​")
    [-1, -2].each do |spacing|
      words = words_of do
        font font_file
        text_box text, at: [LEFT, 700], width: WIDTH, character_spacing: spacing, size: 10, hyphenate: "en"
      end

      assert_inside words, "character_spacing #{spacing}"
    end
  end

  # Prawn breaks these a little early, inside the box, which no specification forbids.
  def test_negative_spacing_breaks_lines_where_prawn_does
    pdf = Prawn::Document.new
    [[-1, :left, 5], [-2, :justify, 4]].each do |spacing, align, line_count|
      box = Prawn::Text::Box.new(TEXT, document: pdf, at: [LEFT, 700], width: WIDTH, align:, character_spacing: spacing, size: 10)
      box.render(dry_run: true)

      assert_equal line_count, box.text.lines.size, "character_spacing #{spacing}"
    end
  end

  def test_a_soft_hyphen_opening_a_line_leaves_it_empty
    box = Prawn::Text::Formatted::Box.new([{text: "­"}, {text: " Alice was here"}], document: Prawn::Document.new, at: [0, 700],
      width: WIDTH, character_spacing: 2)
    box.render

    assert_equal "Alice was here", box.text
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
