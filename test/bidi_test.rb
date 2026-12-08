# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"
require "open3"

# The Unicode Bidirectional Algorithm against Unicode's conformance files, and direction: :auto drawing with it.
class BidiTest < Minitest::Test
  UNICODE = File.join(Oracle::ROOT, "corpus/cache/unicode")
  FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")
  # BidiTest.txt's bitset of paragraph directions: auto, left to right, right to left.
  PARAGRAPH_LEVEL_BY_BIT = {1 => nil, 2 => 0, 4 => 1}.freeze
  REPORTED_FAILURES = 10

  def test_bidi_test_txt_passes
    failures = []
    count = 0
    expected_levels = expected_order = nil
    each_data_line("BidiTest.txt") do |line|
      if line.start_with?("@Levels:")
        expected_levels = line.split(":", 2).last.split.map { (_1 == "x") ? nil : Integer(_1) }
      elsif line.start_with?("@Reorder:")
        expected_order = line.split(":", 2).last.split.map { Integer(_1) }
      elsif !line.start_with?("@")
        input, bitset = line.split(";")
        classes = input.split.map(&:to_sym)
        PARAGRAPH_LEVEL_BY_BIT.each do |bit, paragraph_level|
          next if Integer(bitset, 16).nobits?(bit)

          count += 1
          levels = Gamba::Bidi.levels(classes, paragraph_level)
          next if levels == expected_levels && Gamba::Bidi.visual_order(levels) == expected_order

          failures << "#{input} at paragraph level #{paragraph_level.inspect}: #{levels.inspect}, expected #{expected_levels.inspect}"
        end
      end
    end

    assert_operator count, :>, 770_000
    assert_empty failures.first(REPORTED_FAILURES), "#{failures.size} of #{count} cases fail"
  end

  def test_bidi_character_test_txt_passes
    failures = []
    count = 0
    each_data_line("BidiCharacterTest.txt") do |line|
      code_points, direction, paragraph_level, levels, order = line.split(";")
      code_points = code_points.split.map(&:hex)
      paragraph = Gamba::Bidi::Paragraph.new(code_points.map { Gamba::Bidi.bidi_class(_1) }, [0, 1, nil].fetch(Integer(direction)), code_points)
      resolved = paragraph.levels
      count += 1
      next if paragraph.paragraph_level == Integer(paragraph_level) && resolved == levels.split.map { (_1 == "x") ? nil : Integer(_1) } &&
        Gamba::Bidi.visual_order(resolved) == order.split.map { Integer(_1) }

      failures << "#{line}: #{resolved.inspect} at paragraph level #{paragraph.paragraph_level}"
    end

    assert_operator count, :>, 90_000
    assert_empty failures.first(REPORTED_FAILURES), "#{failures.size} of #{count} cases fail"
  end

  def test_the_data_file_is_built_from_the_unicode_files
    skip CORPUS_MISSING_MESSAGE unless File.exist?(File.join(UNICODE, "DerivedBidiClass.txt"))

    built, status = Open3.capture2(RbConfig.ruby, File.join(Oracle::ROOT, "script/build_bidi_data.rb"), UNICODE)

    assert_predicate status, :success?
    assert_equal File.read(Gamba::Bidi::DATA_FILE), built, "run script/build_bidi_data.rb > data/unicode/bidi.txt"
  end

  def test_left_to_right_text_draws_as_without_a_direction
    text = "Invoice (No. 42), total: 1,234.50 EUR"

    assert_equal render_pdf(text), render_pdf(text, direction: :auto)
    assert_equal render_pdf("#{text}\n#{text}", indent_paragraphs: 20), render_pdf("#{text}\n#{text}", indent_paragraphs: 20, direction: :auto)
  end

  def test_rtl_still_reverses_the_characters_as_prawn_does
    assert_equal ["cba"], drawn("abc", direction: :rtl).map { _1[1] }
  end

  def test_hebrew_with_numbers_and_latin_reads_from_right_to_left
    assert_equal "!ok 123 (םלוע) םולש", visual("שלום (עולם) 123 ok!")
    assert_equal "Total: 42 םולש", visual("Total: 42 שלום")
  end

  def test_a_right_to_left_paragraph_aligns_right_unless_told
    right = drawn("שלום", width: 200)
    left = drawn("שלום", width: 200, align: :left)

    assert_in_delta 200, right.first.first + @document.width_of("שלום"), 0.01
    assert_in_delta 0, left.first.first, 0.01
    assert_in_delta 0, drawn("Hello", width: 200).first.first, 0.01
  end

  def test_each_line_of_a_paragraph_takes_its_first_letter_direction
    lines = drawn("שלום עולם Hello world again", width: @width = 70).group_by { _1[2] }.values

    assert_operator lines.size, :>, 1
    lines.each { |line| assert_in_delta 70, line.map { _1[0] + @document.width_of(_1[1]) }.max, 0.01 }
    assert_in_delta 0, drawn("Hello\nשלום", width: 200).first.first, 0.01
  end

  def test_formatted_fragments_keep_their_format_across_runs
    fragments = drawn([{text: "אבג "}, {text: "דהו", color: "FF0000"}, {text: " xyz"}], width: 200, keep: true)

    assert_equal ["xyz", " ", "והד", " גבא"], fragments.map { _1[1] }
    assert_equal ["FF0000"], fragments.filter_map { _1[3].color }
  end

  def test_a_right_to_left_paragraph_indents_on_the_right
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    pdf = Prawn::Document.new(margin: 0)
    pdf.font FONT
    lefts = []
    pdf.text "שלום", direction: :auto, indent_paragraphs: 20, draw_text_callback: ->(_text, at:, **) { lefts << at[0] }

    assert_in_delta pdf.bounds.width - 20 - pdf.width_of("שלום"), lefts.first, 0.01
  end

  def test_brackets_mirror_in_a_right_to_left_run
    assert_equal "(א)", visual("(א)")
    assert_equal ")א(", drawn("(א)", direction: :rtl).map { _1[1] }.join
  end

  private

  def each_data_line(name, &)
    path = File.join(UNICODE, name)
    skip CORPUS_MISSING_MESSAGE unless File.exist?(path)

    File.foreach(path, chomp: true).map(&:strip).reject { _1.empty? || _1.start_with?("#") }.each(&)
  end

  def render_pdf(text, **options)
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    pdf = Prawn::Document.new(info: {CreationDate: Time.utc(2026)})
    pdf.font FONT
    pdf.text text, **options
    pdf.render
  end

  # What each piece of the text draws, from left to right: its x, its text, its line's baseline and its fragment.
  def drawn(text, width: 400, keep: false, **options)
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    @document = Prawn::Document.new(margin: 0)
    @document.font FONT
    pieces = []
    box = nil
    callback = ->(string, at:, **) { pieces << [at[0], string, at[1], box.instance_variable_get(:@current_fragment)] }
    array = text.is_a?(Array) ? text : [{text:}]
    box = Prawn::Text::Formatted::Box.new(array, {document: @document, at: [0, 500], width:, direction: :auto, draw_text_callback: callback, **options})
    box.extend(CurrentFragment) if keep
    box.render
    pieces.sort_by { [-_1[2], _1[0]] }
  end

  def visual(text)
    drawn(text).map { _1[1] }.join
  end

  # Remembers which fragment the callback draws.
  module CurrentFragment
    def draw_fragment(fragment, *)
      @current_fragment = fragment
      super
    end
  end
end
