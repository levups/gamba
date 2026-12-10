# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"
require "open3"

# The Unicode Bidirectional Algorithm against Unicode's conformance files, and direction: :auto drawing with it.
class BidiTest < Minitest::Test
  UNICODE = File.join(Oracle::ROOT, "corpus/cache/unicode")
  FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")
  KAI = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/gkai00mp.ttf")
  INTER = File.expand_path("fixtures/fonts/Inter-Subset.ttf", __dir__)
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

  def test_directional_formatting_characters_take_no_character_spacing
    marked = "Alice\u200F was \u2067שלום\u2069 beginning\u200E to get very\u200F tired of sitting\u200F by her sister on the\u200E bank"
    long_word = "אבגדהוזח\u200Fטיכלמנ\u200E\u00ADסעפצקרשת\u200Fאבגדהו\u2067זח\u2069\u00ADטיכלמנסע"
    [[marked, 150], [long_word, 40]].product([{}, {hyphenate: "en"}]).each do |(text, width), options|
      plain = Gamba::Bidi.without_formatting_characters(text)

      assert_equal visual_lines(plain, width:, character_spacing: 2, **options), visual_lines(text, width:, character_spacing: 2, **options), "#{text.inspect}, #{options}"
    end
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

  def test_a_wrapped_paragraph_takes_the_levels_of_the_whole_paragraph
    hello = "שלום abc, def"
    overridden = "\u202Eabc def ghi\u202C"

    assert_equal ["abc, םולש", "def"], visual_lines(hello, width: text_width("שלום abc,") + 2)
    assert_equal ["fed cba", "ihg"], visual_lines(overridden, width: text_width("abc def") + 2)
  end

  def test_a_soft_hyphen_the_paragraph_lacks_keeps_the_lines_after_it_in_place
    lines = Gamba::Bidi::ParagraphLines.new("שלום hyphenation word", nil)
    soft_hyphen = 0xAD.chr(Encoding::UTF_8)

    assert_equal [1, 1, 1, 1, 1, 2, 2, 2], lines.next_line_levels("שלום hy#{soft_hyphen}")
    assert_equal [2] * 14, lines.next_line_levels("phenation word")
  end

  def test_white_space_stripped_around_formatting_characters_is_strings_own
    text = "\0\t\n\v\f\r abc\0\t\n\v\f\r "
    stripped = text.dup
    Gamba::Bidi.lstrip!(stripped)

    assert_equal text.lstrip, stripped
    assert_equal text.rstrip, Gamba::Bidi.rstrip(text)
  end

  def test_a_paragraph_on_one_line_takes_the_levels_of_that_line
    alphabet = [0x5D0, 0x5D1, 0x627, 0x61, 0x62, 0x31, 0x663, 0x20, 0x28, 0x29, 0x2C, 0x2D, 0xAD, 0x200F, 0x202B, 0x202D, 0x202C, 0x2067, 0x2068, 0x2069]
      .map { _1.chr(Encoding::UTF_8) }
    random = Random.new(42)
    500.times do
      text = Array.new(random.rand(1..20)) { alphabet.sample(random:) }.join
      [nil, 0, 1].each do |level|
        lines = Gamba::Bidi::ParagraphLines.new(text, level)

        assert_equal Gamba::Bidi.text_levels(text, lines.paragraph_level), lines.next_line_levels(text), "#{text.inspect}, #{level.inspect}"
      end
    end
  end

  def test_fragments_in_a_font_without_unicode_text_are_reordered_with_the_others
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    pdf = Prawn::Document.new(margin: 0)
    pdf.font_families.update("DejaVu" => {normal: FONT})
    pdf.fallback_fonts ["DejaVu"]
    pieces = []
    callback = ->(string, at:, **) { pieces << [at[0], string.encode(Encoding::UTF_8)] }
    Prawn::Text::Formatted::Box.new([{text: "Hello (שלום) 123"}], {document: pdf, at: [0, 500], width: 400, direction: :auto, draw_text_callback: callback}).render

    assert_equal "Hello (םולש) 123", pieces.sort.map(&:last).join
    assert_in_delta 0, pieces.min.first, 0.01
  end

  def test_the_text_left_for_the_next_box_is_the_text_as_given
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    pdf = Prawn::Document.new(margin: 0)
    pdf.font FONT
    text = "שלום \u2066abc 123\u2069 more text here"
    left = Prawn::Text::Formatted::Box.new([{text:}], {document: pdf, at: [0, 500], width: pdf.width_of("שלום abc"), height: 5, direction: :auto}).render

    assert_equal text, left.map { _1[:text] }.join
    assert_equal [], left.filter_map { _1[:direction] }
  end

  def test_a_fragment_with_its_own_direction_is_read_as_written
    pieces = drawn([{text: "a\u200Fb ", direction: :ltr, color: "FF0000"}, {text: "שלום", direction: :rtl, color: "00FF00"}, {text: " xyz"}], keep: true)

    assert_equal "ab םולש xyz", pieces.map { _1[1] }.join
    assert_equal [["ab ", "FF0000"], ["םולש", "00FF00"], [" xyz", nil]], pieces.map { [_1[1], _1[3].color] }
    assert_equal "ab", visual([{text: "\u200F\u200F\u200F", direction: :ltr}, {text: "a"}, {text: "b"}])
  end

  def test_a_balanced_right_to_left_text_sits_on_the_right_of_its_column
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    balanced, wrapped = [{wrap: :balance}, {}].map do |options|
      recorded_lines do
        Gamba.document(page_size: [300, 400], margin: 20) do |document|
          document.register_font "DejaVu", normal: FONT
          document.style :default, font: "DejaVu"
          document.prawn.text_direction :auto
          document.text "שלום עולם זה טקסט ארוך מספיק כדי לעטוף לשתי שורות", **options
        end.to_s
      end
    end

    assert_operator balanced.size, :>, 1
    assert_in_delta wrapped.map { _1[3] }.max, balanced.map { _1[3] }.max, 0.01
  end

  def test_character_spacing_stays_between_the_pieces_of_a_fragment
    [["שלום abc 12 דף xyz 34 עוד", 3], ["שלום abc def", 2]].each do |text, spacing|
      pieces = drawn(text, width: 300, character_spacing: spacing)
      ends = pieces.map { |x, string| x + @document.character_spacing(spacing) { @document.width_of(string) } }

      assert_in_delta 300, ends.max, 0.01, text
      pieces.each_cons(2).zip(ends) { |((_x, _string), (next_x, _next)), piece_end| assert_in_delta piece_end + spacing, next_x, 0.01, text }
    end
  end

  def test_a_link_drawn_reversed_reads_as_written
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    pdf = Prawn::Document.new(margin: 0)
    pdf.font_families.update("DejaVu" => {normal: FONT, bold: FONT.sub("DejaVuSans", "DejaVuSans-Bold")})
    pdf.font "DejaVu"
    words = []
    pdf.define_singleton_method(:tag_link) do |_target, link_words, &block|
      words << link_words
      block.call
    end
    pdf.text "שלום <link href='https://example.com'>קישור</link> עולם", inline_format: true, direction: :auto
    pdf.text "עולם <link href='https://example.com'>שלום123</link> עולם", inline_format: true, direction: :auto
    pdf.text "טקסט <link href='https://example.com'><b>שלום</b> עולם</link> סוף", inline_format: true, direction: :auto

    assert_equal ["קישור", "שלום123", "שלום עולם"], words.reject(&:empty?)
  end

  def test_the_rest_of_a_paragraph_in_another_box_goes_on_with_its_levels
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    [["שלום abc - def", "שלום abc", "- def"], ["abc \u202Edef ghi jkl\u202C mno", "abc fed", "lkj ihg"]].each do |text, first_line, second_line|
      [{}, {indent_paragraphs: 10}].each do |options|
        lines = recorded_lines do
          pdf = Prawn::Document.new(margin: 0)
          pdf.font FONT
          pdf.bounding_box([0, 700], width: pdf.width_of(Gamba::Bidi.without_formatting_characters(first_line)) + 2 + options.fetch(:indent_paragraphs, 0)) { pdf.text text, direction: :auto, **options }
        end

        assert_equal second_line, lines[1][1], "#{text.inspect}, #{options}: #{lines.map { _1[1] }}"
      end
    end
  end

  def test_combining_marks_stay_after_their_letter
    text = "שָלוֹם"

    assert_equal text.grapheme_clusters.reverse.join, visual(text)
  end

  def test_formatting_characters_the_fonts_lack_still_steer_a_native_text
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    lines = recorded_lines do
      Gamba.document(page_size: [300, 200], margin: 20) do |document|
        document.register_font "DejaVu", normal: FONT
        document.style :default, font: "DejaVu"
        document.prawn.text_direction :auto
        document.text "\u2066abc\u2069 שלום"
      end.to_s
    end

    assert_equal ["םולש abc"], lines.map { _1[1] }
  end

  def test_a_fragment_with_its_own_direction_draws_without_formatting_characters
    assert_equal "abc def", visual([{text: "abc \u2066def\u2069", direction: :ltr}])
  end

  def test_formatting_characters_after_text_in_a_built_in_font_steer_the_order
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    ["Hello \u200F\u05e9\u05dc\u05d5\u05dd world", "Hello \u2067\u05e9\u05dc\u05d5\u05dd\u2069 world"].each do |text|
      native = recorded_lines do
        Gamba.document(page_size: [400, 200], margin: 20) do |document|
          document.register_font "DejaVu", normal: FONT
          document.fallback_fonts "DejaVu"
          document.prawn.text_direction :auto
          document.text text
        end.to_s
      end
      prawn = recorded_lines do
        pdf = Prawn::Document.new
        pdf.font_families.update("DejaVu" => {normal: FONT})
        pdf.fallback_fonts ["DejaVu"]
        pdf.text text, direction: :auto
      end

      [native, prawn].each { |lines| assert_equal ["Hello \u05dd\u05d5\u05dc\u05e9 world"], lines.map { _1[1].encode(Encoding::UTF_8) }, text.inspect }
    end
  end

  def test_text_in_another_encoding_draws_with_fallback_fonts
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    lines = recorded_lines do
      pdf = Prawn::Document.new
      pdf.font_families.update("DejaVu" => {normal: FONT})
      pdf.fallback_fonts ["DejaVu"]
      pdf.text (+"Caf\xE9").force_encoding(Encoding::Windows_1252), direction: :auto
    end

    assert_equal ["Café"], lines.map { _1[1].encode(Encoding::UTF_8) }
  end

  def test_a_mark_stays_in_a_text_font_without_a_family
    skip CORPUS_MISSING_MESSAGE unless File.exist?(KAI)

    lines = recorded_lines do
      pdf = Prawn::Document.new
      pdf.font_families.update("Kai" => {normal: KAI})
      pdf.font FONT
      pdf.fallback_fonts ["Kai"]
      pdf.text "abc \u200Fdef", direction: :auto
    end

    assert_equal ["abc def"], lines.map { _1[1] }
  end

  def test_a_mark_in_a_fallback_font_leaves_its_line_as_high
    skip CORPUS_MISSING_MESSAGE unless File.exist?(KAI)

    [false, true].each do |native|
      heights = ["Hello\u200E world", "Hello world"].map do |text|
        pdf = Prawn::Document.new
        pdf.font_families.update("Kai" => {normal: KAI})
        pdf.fallback_fonts ["Kai"]
        box = Prawn::Text::Formatted::Box.new([{text:}], document: pdf, at: [0, 500], width: 300, direction: :auto)
        box.extend(Gamba::Layout::AutomaticFallback) if native
        box.render
        box.height
      end

      assert_in_delta heights.last, heights.first, 0.01, "native: #{native}"
    end
  end

  def test_a_native_table_cell_measures_its_text_without_formatting_characters
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Gamba.document do |document|
      document.register_font "DejaVu", normal: FONT
      document.register_font "Inter", normal: INTER
      document.fallback_fonts "DejaVu"
      document.prawn.text_direction :auto
      widths = ["Hello \u2067שלום\u2069 world", "Hello שלום world"].map do |text|
        width = nil
        document.prawn.font("Inter") { width = Gamba::Layout::AutomaticFallback.width_of(document.prawn, text, {}) }
        width
      end

      assert_in_delta widths.last, widths.first, 0.01
    end
  end

  def test_a_table_cell_measures_its_text_as_its_box_draws_it
    pdf = Prawn::Document.new
    pdf.font INTER
    pdf.text_direction :auto

    [{}, {inline_format: true}].each do |options|
      texts = ["Hello world", "Hello \u2067world\u2069\u200E"]
      # Inline formatting reads UTF-8 only.
      texts << texts.last.encode(Encoding::UTF_16LE) unless options[:inline_format]
      widths = texts.map do |text|
        pdf.make_table([[text]], cell_style: options).cells.first.natural_content_width
      end

      widths.drop(1).each { assert_in_delta widths.first, _1, 0.01, options.inspect }
    end
    assert_operator pdf.width_of("ab\u200Fcd"), :>, pdf.width_of("abcd"), "width_of measures the string it is given, as draw_text draws it"
  end

  def test_formatting_characters_in_utf16_text_go_to_a_unicode_font
    skip CORPUS_MISSING_MESSAGE unless File.exist?(KAI)

    lines = recorded_lines do
      pdf = Prawn::Document.new
      pdf.font_families.update("Kai" => {normal: KAI})
      pdf.fallback_fonts ["Kai"]
      pdf.text "abc \u200Fdef".encode(Encoding::UTF_16LE), direction: :auto
    end

    assert_equal ["abc def"], lines.map { _1[1].encode(Encoding::UTF_8) }
  end

  def test_formatting_characters_no_unicode_font_holds_raise_in_a_native_text
    ["\u202Eabc def\u202C", "\u200FHello world"].each do |text|
      error = assert_raises(Prawn::Errors::IncompatibleStringEncoding, text.inspect) do
        Gamba.document do |document|
          document.prawn.text_direction :auto
          document.text text
        end.to_s
      end

      assert_match "fallback_fonts", error.message
    end
    left_out = Gamba.document do |document|
      document.missing_glyphs { "" }
      document.prawn.text_direction :auto
      document.text "\u200FHello world"
    end

    assert_kind_of String, left_out.to_s
  end

  def test_formatting_characters_no_unicode_font_holds_leave_a_left_to_right_native_text
    ["Call \u200E+33 1 23 45 67 89", "Hello \u2066world\u2069"].each do |text|
      document = Gamba.document do |native|
        native.prawn.text_direction :auto
        native.text text
      end

      assert_kind_of String, document.to_s, text.inspect
    end
  end

  def test_indented_paragraphs_mixing_encodings_render
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    pdf = Prawn::Document.new
    pdf.font FONT
    pdf.formatted_text [{text: "été "}, {text: (+"\xE9t\xE9").force_encoding(Encoding::Windows_1252)}], direction: :auto, indent_paragraphs: 10

    assert_equal 1, pdf.page_count
  end

  def test_white_space_a_line_breaks_on_goes_past_formatting_characters
    [["aaa bbb \u200F ccc", "aaa bbb"], ["אאא בבב \u2067 גגג\u2069", "אאא בבב"]].each do |text, first_line|
      lines = drawn(text, width: text_width(first_line) + 1).chunk_while { _1[2] == _2[2] }.map { |line| line.map { _1[1] }.join }

      assert_equal 2, lines.size, text.inspect
      lines.each { assert_equal _1.strip, _1, text.inspect }
    end
  end

  def test_the_word_break_follows_the_last_piece_of_its_line
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    tagged, plain = [{pdf: :ua, lang: "he", info: {Title: "Post"}}, {lang: "he", info: {Title: "Post"}}].map do |options|
      drawn_strings = []
      Gamba.document(page_size: [220, 400], margin: 20, **options) do |document|
        document.register_font "DejaVu", normal: FONT
        document.style :default, font: "DejaVu"
        document.prawn.text_direction :auto
        document.prawn.define_singleton_method(:draw_text!) do |text, options|
          drawn_strings << [text.dup, options[:at][1]]
          super(text, options)
        end
        document.text "שלום abc עולם def טקסט ghi נוסף jkl מילים"
      end.to_s
      drawn_strings
    end
    broken = tagged.each_index.select { tagged[_1][0] == "#{plain[_1][0]} " }

    refute_empty broken
    broken.each { assert_operator tagged[_1 + 1]&.last, :!=, tagged[_1].last, tagged[_1].first }
  end

  def test_a_fragment_without_text_keeps_its_callback
    recorder = Class.new do
      attr_reader :count

      def render_in_front(_fragment)
        @count = count.to_i + 1
      end
    end.new
    drawn([{text: "שלום abc"}, {text: " ", callback: recorder}])

    assert_equal 1, recorder.count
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

  # The text of each line, from left to right.
  def visual_lines(text, width:, **options)
    drawn(text, width:, **options).chunk_while { _1[2] == _2[2] }.map { |line| line.map { _1[1] }.join }
  end

  def text_width(string)
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Prawn::Document.new.tap { _1.font FONT }.width_of(string)
  end

  # Remembers which fragment the callback draws.
  module CurrentFragment
    def draw_fragment(fragment, *)
      @current_fragment = fragment
      super
    end
  end
end
