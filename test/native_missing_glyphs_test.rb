# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# What a document draws for a character no font has, instead of raising: a transliteration, a mark, nothing.
class NativeMissingGlyphsTest < Minitest::Test
  DEJAVU = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")

  def test_a_character_no_font_has_is_drawn_as_its_replacement
    asked = []
    document = Gamba.document do |yielded|
      yielded.missing_glyphs do |character|
        asked << character
        {"翻" => "fan", "訳" => "yi"}.fetch(character)
      end
      yielded.text "Alice 翻訳 Bob 翻"
    end

    assert_equal ["Alice fanyi Bob fan"], Gamba::PdfCheck.text_lines(document.to_s).first
    assert_equal %w[翻 訳], asked
  end

  def test_the_fallback_fonts_draw_what_they_have_before_any_replacement
    skip CORPUS_MISSING_MESSAGE unless File.exist?(DEJAVU)

    asked = []
    document = Gamba.document do |yielded|
      yielded.register_font "DejaVu", normal: DEJAVU
      yielded.fallback_fonts "DejaVu"
      yielded.missing_glyphs { asked << _1 and "?" }
      yielded.text "Παπαδόπουλος 翻"
    end

    assert_equal ["Παπαδόπουλος ?"], Gamba::PdfCheck.text_lines(document.to_s).first
    assert_equal ["翻"], asked
  end

  # A text is measured several times, by a row, a table, a balanced wrap: the block, which may report the character,
  # is called once.
  def test_the_block_is_called_once_per_character_wherever_the_text_is
    calls = Hash.new(0)
    Gamba.document do |document|
      document.missing_glyphs { |character| calls[character] += 1 and "?" }
      document.footer { |footer, _page| footer.text "Page 翻" }
      document.text "Alice 翻", color: "333333"
      document.row { _1.text "Bob 翻 and more words to wrap", wrap: :balance, width: 80 }
      document.table [{name: "Alice 訳", city: "Paris"}], columns: {name: {width: :fit}, city: {}}
    end.to_s

    assert_equal({"翻" => 1, "訳" => 1}, calls)
  end

  def test_an_empty_replacement_leaves_the_character_out
    document = Gamba.document do |yielded|
      yielded.missing_glyphs { "" }
      yielded.text "Alice 翻 Bob"
    end

    assert_equal ["Alice  Bob"], Gamba::PdfCheck.text_lines(document.to_s).first
  end

  def test_a_replacement_no_font_has_or_no_string_raises
    error = assert_raises(Prawn::Errors::IncompatibleStringEncoding) do
      Gamba.document { _1.missing_glyphs { "訳" }.text "翻" }.to_s
    end

    assert_equal "the text \"翻\": missing_glyphs returned \"訳\" for \"翻\" (U+7FFB), and it is in none of the fonts tried either: \"Helvetica\"", error.message

    error = assert_raises(ArgumentError) { Gamba.document { _1.missing_glyphs { nil }.text "翻" }.to_s }

    assert_equal "missing_glyphs returned nil for \"翻\" (U+7FFB): return the String to draw in its place, \"\" to leave it out", error.message
  end

  def test_missing_glyphs_takes_a_block
    error = assert_raises(ArgumentError) { Gamba.document.missing_glyphs }

    assert_equal "missing_glyphs takes a block, which receives the character and returns what to draw in its place", error.message
  end
end
