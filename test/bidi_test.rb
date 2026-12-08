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

  def test_a_paragraph_keeps_its_direction_in_the_box_that_goes_on_with_it
    hebrew = "שלום עולם " * 3
    text = "#{hebrew}Hello world עוד טקסט"
    [0, 20].each do |indent|
      right_edges = lines_of(text, height: nil, indent_paragraphs: indent).map { _1.last.round(1) }

      assert_operator right_edges.size, :>, 1
      assert_equal [(right_edges.max - indent).round(1), *[right_edges.max] * (right_edges.size - 1)], right_edges, "indent_paragraphs: #{indent}"
    end
    pages = lines_of(text, height: 15)

    assert_operator pages.map(&:first).uniq.size, :>, 1
    assert_equal [pages.first.last.round(1)], pages.map { _1.last.round(1) }.uniq
  end

  def test_an_isolate_across_fragments_does_not_set_the_paragraph_direction
    fragments = drawn([{text: "\u2068"}, {text: "שלום", color: "FF0000"}, {text: "\u2069 says hello"}], width: 400)

    assert_in_delta 0, fragments.first.first, 0.01
  end

  def test_directional_formatting_characters_steer_the_order_but_are_not_drawn
    controlled = "Say \u202Dשלום\u202C to \u2067עולם\u2069 now\u200F."
    plain = "Say שלום to עולם now."
    plain_pieces = drawn(plain)
    width = @document.width_of(plain) + 0.01
    pieces = drawn(controlled, width:)
    font = @document.font

    assert_equal [], pieces.flat_map { _1[1].chars }.reject { font.glyph_present?(_1) }, "no .notdef glyph drawn"
    assert_equal "Say שלום to םלוע now.", visual(controlled)
    assert_equal [pieces.first[2]], pieces.map { _1[2] }.uniq, "fits the line the same text fits without them"
    extent = ->(drawn_pieces) { drawn_pieces.map { _1[0] + @document.width_of(_1[1]) }.max - drawn_pieces.first[0] }

    assert_in_delta extent.call(plain_pieces), extent.call(pieces), 0.01
  end

  def test_a_mirror_image_the_font_lacks_is_not_drawn
    assert_equal "∕אב", visual("בא∕")
    assert_equal ")", Gamba::Bidi.mirror("(")
    assert_equal "(", Gamba::Bidi.mirror("(") { false }
  end

  def test_a_paragraph_keeps_its_direction_on_the_pages_a_native_text_goes_on_to
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    lines = recorded_lines do
      Gamba.document(page_size: [300, 200], margin: 20) do |document|
        document.register_font "DejaVu", normal: FONT
        document.style :default, font: "DejaVu"
        document.prawn.text_direction :auto
        document.text "שלום #{"Hello world " * 150}"
      end.to_s
    end

    assert_operator lines.map(&:first).uniq.size, :>, 2
    lines.each { |page, _text, _left, right, box_right| assert_in_delta box_right, right, 0.01, "page #{page}" }
  end

  def test_a_header_drawn_at_a_page_break_leaves_the_paragraph_direction_alone
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    [["Page header", "שלום #{"Hello world " * 50}", :right], ["כותרת", "Hello #{"world שלום " * 50}", :left]].each do |header, body, side|
      lines = recorded_lines do
        pdf = Prawn::Document.new(page_size: [300, 200], margin: 20)
        pdf.font FONT
        pdf.on_page_create { pdf.text header, direction: :auto }
        pdf.text body, direction: :auto
      end
      body_lines = lines.reject { _1[1] == header || _1[1] == header.reverse }

      assert_operator body_lines.map(&:first).uniq.size, :>, 1
      body_lines.each do |page, _text, left, right, box_right, box_left|
        (side == :right) ? assert_in_delta(box_right, right, 0.01, "page #{page}") : assert_in_delta(box_left, left, 0.01, "page #{page}")
      end
    end
  end

  def test_a_paragraph_without_letters_is_left_to_right_whatever_follows
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    [{}, {indent_paragraphs: 0}].each do |options|
      lines = recorded_lines do
        pdf = Prawn::Document.new
        pdf.font FONT
        pdf.text "123\nשלום", direction: :auto, **options
      end
      _page, text, left, _right, _box_right, box_left = lines.first

      assert_equal "123", text
      assert_in_delta box_left, left, 0.01, options.inspect
    end
  end

  def test_justified_right_to_left_lines_fill_the_box_from_edge_to_edge
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    lines = recorded_lines do
      pdf = Prawn::Document.new(page_size: [240, 400], margin: 20)
      pdf.font FONT
      pdf.text "שלום עולם Hello world זהו טקסט ארוך למדי " * 4, align: :justify, direction: :auto
    end

    assert_operator lines.size, :>, 2
    lines.each do |_page, text, left, right, box_right, box_left|
      assert_in_delta box_right, right, 0.01, text
      assert_in_delta box_left, left, 0.01, text unless text == lines.last[1]
    end
  end

  def test_justified_rtl_lines_fill_the_box_from_edge_to_edge
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    lines = recorded_lines do
      pdf = Prawn::Document.new(page_size: [240, 400], margin: 20)
      pdf.font FONT
      pdf.text "שלום עולם זהו טקסט ארוך למדי שנכתב כדי לבדוק יישור " * 3, align: :justify, direction: :rtl
    end

    assert_operator lines.size, :>, 2
    lines.each do |_page, text, left, right, box_right, box_left|
      assert_in_delta box_right, right, 0.01, text
      assert_in_delta box_left, left, 0.01, text unless text == lines.last[1]
    end
  end

  def test_rtl_fragments_read_as_written_on_the_page_they_go_on_to
    text = "abcd efgh ijkl mnop qrst uvwx yzab cdef ghij klmn opqr stuv"

    [:justify, :left].each do |align|
      lines = recorded_lines do
        Prawn::Document.new(page_size: [200, 75], margin: 30) do
          formatted_text [{text:, direction: :rtl}], align:
        end
      end

      assert_equal [1, 2, 3], lines.map(&:first), align
      assert_equal text, lines.map { _1[1].reverse }.join(" "), align
    end
  end

  # Character spacing can leave a wrapped line slightly too wide, which justification squeezes with negative word
  # spacing: the line still spans the box.
  def test_justified_right_to_left_lines_squeezed_by_character_spacing_fill_the_box
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    %i[rtl auto].each do |direction|
      lines = recorded_lines do
        pdf = Prawn::Document.new(page_size: [300, 400], margin: [20, 50, 20, 50])
        pdf.font FONT
        pdf.character_spacing(1.5) { pdf.text "שלום עולם זהו טקסט ארוך למדי שנכתב כדי לבדוק יישור " * 3, align: :justify, direction: }
      end

      assert_operator lines.size, :>, 2
      lines.each do |_page, text, left, right, box_right, box_left|
        assert_in_delta box_right, right, 0.01, "#{direction}: #{text}"
        assert_in_delta box_left, left, 0.01, "#{direction}: #{text}" unless text == lines.last[1]
      end
    end
  end

  # Records each line a text box draws: its page, its text, its left and right edges, and those of its box.
  module LineRecorder
    class << self
      attr_accessor :lines
    end

    def draw_fragment(fragment, *)
      super
      return unless @inked && LineRecorder.lines

      line = (LineRecorder.lines[[@document.page_number, @at[1] + fragment.baseline, object_id]] ||= [@document.page_number, +"", Float::INFINITY, -Float::INFINITY, @at[0] + @width, @at[0]])
      line[1] << fragment.text
      line[2] = [line[2], fragment.left].min
      line[3] = [line[3], fragment.right].max
    end
  end
  Prawn::Text::Formatted::Box.prepend(LineRecorder)

  private

  def recorded_lines
    LineRecorder.lines = {}
    yield
    LineRecorder.lines.values
  ensure
    LineRecorder.lines = nil
  end

  # Each line drawn in a narrow box of the given height, moved on to new pages: its page and its right edge.
  def lines_of(text, height:, **options)
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    pdf = Prawn::Document.new(margin: 0)
    pdf.font FONT
    width = pdf.width_of("שלום עולם " * 3) + 25
    lines = Hash.new { |hash, key| hash[key] = [] }
    callback = ->(string, at:, **) { lines[[pdf.page_number, (pdf.y + at[1]).round(2)]] << (at[0] + pdf.width_of(string)) }
    pdf.bounding_box([0, 700], width:, height:) { pdf.text text, direction: :auto, draw_text_callback: callback, **options }
    lines.map { |(page, _y), rights| [page, rights.max] }
  end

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
