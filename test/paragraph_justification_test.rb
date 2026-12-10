# frozen_string_literal: true

require_relative "test_helper"
require "timeout"
require "gamba/prawn"

# justify: :paragraph breaks the lines of a justified text over each whole paragraph, as TeX does, so that its spaces
# stretch or shrink about as much on every line. Off unless asked, in Prawn's API and Gamba's own.
class ParagraphJustificationTest < Minitest::Test
  FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")
  ALICE = "Alice was beginning to get very tired of sitting by her sister on the bank, and of having nothing to do: once " \
    "or twice she had peeped into the book her sister was reading, but it had no pictures or conversations in it, and " \
    "what is the use of a book, thought Alice, without pictures or conversations? So she was considering in her own " \
    "mind (as well as she could, for the hot day made her feel very sleepy and stupid), whether the pleasure of making " \
    "a daisy-chain would be worth the trouble of getting up and picking the daisies, when suddenly a White Rabbit with " \
    "pink eyes ran close by her."
  WIDTH = 200
  SECONDS = 10

  def test_prawn_text_is_written_byte_for_byte_as_before_unless_asked
    plain = column(ALICE)

    assert_equal plain, column(ALICE, justify: :line)
    assert_equal column(ALICE, align: :left), column(ALICE, align: :left, justify: :paragraph)
  end

  def test_a_paragraph_spreads_its_spacing_evenly_and_keeps_its_words
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    by_line = column(ALICE, font: FONT, hyphenate: "en")
    by_paragraph = column(ALICE, font: FONT, hyphenate: "en", justify: :paragraph)

    refute_equal by_line, by_paragraph
    assert_operator loosest_space(by_paragraph), :<, loosest_space(by_line) * 0.7
    assert_equal ALICE, Gamba::PdfCheck.text_lines(by_paragraph).first.join("\n").gsub("­\n", "").split.join(" ")
  end

  def test_justified_lines_reach_both_edges_even_with_their_spaces_shrunk
    pdf = column(ALICE, justify: :paragraph)
    lines = Gamba::PdfCheck.text_layout(pdf).first.glyphs.group_by(&:last).sort.map(&:last)
    word_spacings = pdf_word_spacings(pdf)

    assert_operator word_spacings.min, :<, 0, "no line shrinks its spaces"
    lines[0..-2].each do |line|
      last = line.max_by { _1[3] }
      right = last[3] + Prawn::Document.new.width_of(last[0])
      assert_in_delta 36 + WIDTH, right, 0.5, line.map(&:first).join
    end
  end

  def test_a_paragraph_breaks_as_well_across_pages_as_on_one
    paragraphs = Array.new(3) { ALICE * 3 }.join("\n")
    [{}, {hyphenate: "en"}, {hyphenate: "en", inline_format: true}].each do |options|
      text = options[:inline_format] ? paragraphs.gsub("sister", "<b>sister</b>") : paragraphs
      tall = lines_of(Prawn::Document.new(page_size: [300, 8000], margin: 50) { text text, align: :justify, justify: :paragraph, **options }.render)
      paged = lines_of(Prawn::Document.new(page_size: [300, 300], margin: 50) { text text, align: :justify, justify: :paragraph, **options }.render)

      assert_operator paged.size, :>, 5, options
      assert_equal tall.flatten, paged.flatten, options
    end
  end

  def test_a_paragraph_wrapped_line_by_line_stays_so_across_pages
    text = "Alice opened #{"x" * 60} and then #{ALICE * 3}"
    tall = lines_of(Prawn::Document.new(page_size: [300, 8000], margin: 50) { text text, align: :justify, justify: :paragraph }.render)
    paged = lines_of(Prawn::Document.new(page_size: [300, 300], margin: 50) { text text, align: :justify, justify: :paragraph }.render)

    assert_operator paged.size, :>, 2
    assert_equal tall.flatten, paged.flatten
  end

  def test_a_paragraph_breaks_as_in_one_box_when_boxes_come_in_between
    spans = [{text: "a b c d e f g h i j k l m n o p q r s t u v w x y z " * 4, size: 3}, {text: ALICE * 2}]
    options = {at: [0, 700], width: 200, align: :justify, justify: :paragraph}
    one_box = Prawn::Document.new { formatted_text_box spans, height: 5000, **options }
    chained = Prawn::Document.new do
      rest = formatted_text_box spans, height: 40, **options
      formatted_text_box [{text: "Bob opened the door. " * 20}], height: 60, **options, at: [250, 700]
      start_new_page
      formatted_text_box rest, height: 5000, **options
    end

    assert_equal lines_of(one_box.render).flatten, lines_of(chained.render).flatten.grep_v(/Bob|door/)
  end

  def test_a_box_shrunk_to_fit_in_between_leaves_the_plan_of_the_rest
    spans = [{text: "a b c d e f g h i j k l m n o p q r s t u v w x y z " * 4, size: 3}, {text: ALICE * 2}]
    options = {at: [0, 700], width: 200, align: :justify, justify: :paragraph}
    one_box = Prawn::Document.new { formatted_text_box spans, height: 5000, **options }
    chained = Prawn::Document.new do
      rest = formatted_text_box spans, height: 40, **options
      formatted_text_box [{text: "Bob opened the door. " * 40}], height: 20, overflow: :shrink_to_fit, **options, at: [250, 700]
      start_new_page
      formatted_text_box rest, height: 5000, **options
    end

    assert_equal lines_of(one_box.render).flatten, lines_of(chained.render).flatten.grep_v(/Bob|door/)
  end

  def test_an_inline_formatted_paragraph_breaks_across_pages_as_on_one
    words = "Alice opened #{"x" * 60} and then #{ALICE * 3}".split.each_with_index.map { |word, index| index.even? ? "<b>#{word}</b>" : "<i>#{word}</i>" }
    text = words.join(" ")
    tall = lines_of(Prawn::Document.new(page_size: [300, 8000], margin: 50) { text text, align: :justify, justify: :paragraph, inline_format: true }.render)
    [200, 270, 300].each do |height|
      paged = lines_of(Prawn::Document.new(page_size: [300, height], margin: 50) { text text, align: :justify, justify: :paragraph, inline_format: true }.render)

      assert_equal tall.flatten, paged.flatten, height
    end
  end

  def test_a_box_widening_line_by_line_stretches_no_line_past_it
    Prawn::Text::Formatted::Box.extensions << Module.new { def available_width = 80 + height * 2 }
    pdf = Prawn::Document.new
    pdf.formatted_text_box [{text: "#{ALICE[/\A.*?in it/]}."}], at: [0, 700], width: 300, height: 300, align: :justify, justify: :paragraph

    assert_operator pdf_word_spacings(pdf.render).max, :<, 60
  ensure
    Prawn::Text::Formatted::Box.extensions.clear
  end

  def test_the_rest_a_text_box_gives_back_breaks_as_in_one_box
    text = "Alice opened #{"x" * 80} and then #{ALICE * 3}"
    options = {at: [0, 7900], width: 200, align: :justify, justify: :paragraph}
    one_box = Prawn::Document.new(page_size: [612, 8000]) { text_box text, height: 5000, **options }
    chained = Prawn::Document.new(page_size: [612, 8000]) do
      rest = text_box text, height: 80, **options
      start_new_page
      text_box rest, height: 5000, **options
    end

    assert_equal lines_of(one_box.render).flatten, lines_of(chained.render).flatten
  end

  def test_a_word_hyphenated_over_several_lines_leaves_its_paragraph_planned
    once = "Alice was beginning to get very tired of sitting by her sister on the bank, and of having nothing to do."
    text = "#{once} Alice thought of internationalization and incomprehensibilities. #{once}"
    narrow = ->(**options) { lines_of(Prawn::Document.new { bounding_box([0, cursor], width: 102) { text text, align: :justify, hyphenate: "en", **options } }.render) }

    refute_equal narrow.call, narrow.call(justify: :paragraph)
  end

  def test_a_text_as_wide_as_its_box_stays_on_one_line
    native = Gamba.document { |document| document.stack { |stack| stack.text "Alice was here", width: :fit, align: :justify, justify: :paragraph } }
    pdf = Prawn::Document.new
    pdf.text_box "Alice opened the door", at: [0, 700], width: pdf.width_of("Alice opened the door"), align: :justify, justify: :paragraph

    assert_equal [["Alice was here"]], lines_of(native.to_s)
    assert_equal [["Alice opened the door"]], lines_of(pdf.render)
  end

  def test_a_last_line_a_hair_wider_than_the_box_is_not_planned
    text = ALICE.split.first(22).join(" ")
    pdf = Prawn::Document.new
    pdf.text_box text, at: [0, 700], width: pdf.width_of("nothing to do: once") - 0.00005, align: :justify, justify: :paragraph
    lines = lines_of(pdf.render).first

    assert_equal text, lines.join(" ")
    assert_operator lines.last.split.size, :>, 1, "the line planned last broke in two"
  end

  def test_a_last_line_exactly_as_wide_as_the_box_stays_whole
    pdf = Prawn::Document.new
    ALICE.split.each_cons(5).map { _1.join(" ") }.uniq.each do |line|
      box_lines = [:line, :paragraph].map do |justify|
        box = Prawn::Text::Box.new("#{line} #{line}", document: pdf, at: [0, 700], width: pdf.width_of(line, size: 12), size: 12, align: :justify, justify:)
        box.render(dry_run: true)
        box.text.lines.map(&:chomp)
      end
      next unless box_lines.first == [line, line]

      assert_equal box_lines.first, box_lines.last, line
    end
  end

  def test_a_compound_word_as_wide_as_the_box_stays_whole
    pdf = Prawn::Document.new
    %w[daisy-chain co-op re-enter self-made half-asleep].product([2, 3], (8..14).to_a).each do |word, copies, size|
      box_lines = [:line, :paragraph].map do |justify|
        box = Prawn::Text::Box.new(([word] * copies).join(" "), document: pdf, at: [0, 700], width: pdf.width_of(word, size:), size:, align: :justify,
          justify:)
        box.render(dry_run: true)
        box.text.lines.map(&:chomp)
      end
      next unless box_lines.first == [word] * copies

      assert_equal box_lines.first, box_lines.last, "#{copies} #{word} at #{size} pt"
    end
  end

  def test_a_right_to_left_paragraph_starts_no_line_before_its_box
    pdf = Prawn::Document.new
    (150..260).step(5).each do |width|
      lefts = []
      Prawn::Text::Formatted::Box.new([{text: ALICE}], document: pdf, at: [100, 700], width:, align: :justify, direction: :rtl, justify: :paragraph,
        draw_text_callback: ->(_text, options) { lefts << options[:at][0] }).render

      assert_operator lefts.min, :>=, 100 - 0.001, "width #{width}"
    end
  end

  def test_a_right_to_left_native_paragraph_drawn_from_its_layout_stays_in_its_box
    pdf = Prawn::Document.new(margin: 0)
    pdf.text_direction = :rtl
    pdf.gamba { |document| document.stack(width: WIDTH) { _1.text ALICE, align: :justify, justify: :paragraph } }
    lefts = Gamba::PdfCheck.text_layout(pdf.render).first.glyphs.map { _1[3] }

    assert_operator lefts.min, :>=, -0.01
    assert_operator lefts.max, :<, WIDTH
  end

  def test_a_spaced_dash_ends_a_line_rather_than_start_the_next
    words = ALICE.split.first(24)
    random = Random.new(42)
    pdf = Prawn::Document.new
    starting_with_a_dash = [:line, :paragraph].to_h { [_1, 0] }
    40.times do
      text = Array.new(60) { (random.rand < 0.15) ? "-" : words.sample(random:) }.join(" ")
      width = random.rand(90..260)
      starting_with_a_dash.each_key do |justify|
        box = Prawn::Text::Box.new(text, document: pdf, at: [0, 700], width:, height: 10_000, align: :justify, justify:)
        box.render(dry_run: true)
        starting_with_a_dash[justify] += box.text.lines.count { _1.start_with?("-") }
      end
    end

    assert_operator starting_with_a_dash[:paragraph], :<=, starting_with_a_dash[:line]
  end

  def test_a_word_ending_at_a_hyphen_breaks_at_the_space_after_it_at_no_cost
    pdf = Prawn::Document.new
    box = Prawn::Text::Box.new("pre- of pre- pre- nothing pre- or pre- do of of do of", document: pdf, at: [0, 700], width: 159, align: :justify,
      justify: :paragraph)
    box.render(dry_run: true)

    assert_equal ["pre- of pre- pre- nothing pre-", "or pre- do of of do of"], box.text.lines.map(&:chomp)
  end

  def test_a_colored_paragraph_breaks_across_pages_as_an_uncolored_one
    spans = ->(color) { [{text: "a b c d e f g h i j k l m n o p q r s t u v w x y z " * 4, size: 3}, {text: ALICE * 2}].map { _1.merge(color:) } }
    [150, 153, 180, 321].each do |height|
      paged = ->(color) { lines_of(Gamba.document(page_size: [280, height], margin: 40) { _1.text spans.call(color), align: :justify, justify: :paragraph }.to_s) }

      assert_equal paged.call(nil), paged.call("aa0000"), height
    end
  end

  def test_a_text_in_a_fallback_font_is_planned
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Gamba.last_resort_font = Pathname.new(FONT)
    text = "Alice saw the arrow → on the bank. #{ALICE}"
    planned = Gamba.document { _1.text text, align: :justify, justify: :paragraph }.to_s

    assert_includes Gamba::PdfCheck.text_lines(planned).first.join(" "), "→"
  ensure
    Gamba.last_resort_font = nil
  end

  def test_no_space_shrinks_below_nothing_on_a_line_in_several_sizes
    spans = Array.new(40) { |index| (index % 6 == 0) ? "word<font size='150'> </font>" : "<font size='3'>ab cd</font> " }.join
    smallest_space = Prawn::Document.new.font.compute_width_of(" ", size: 3)
    (80..400).step(40).each do |width|
      pdf = Prawn::Document.new(page_size: [500, 5000])
      pdf.bounding_box([0, pdf.cursor], width:) { pdf.text spans, align: :justify, justify: :paragraph, inline_format: true }

      assert_operator pdf_word_spacings(pdf.render).min, :>=, -smallest_space / 3 - 1e-6, width
    end
  end

  def test_a_word_wider_than_the_line_in_its_own_size_leaves_the_rest_in_the_box_size
    font_sizes = ->(**options) do
      pdf = Prawn::Document.new
      pdf.formatted_text_box [{text: "x" * 80, size: 20}, {text: " and then Alice went on with the rest" * 3}], at: [0, 700], width: WIDTH, align: :justify, **options
      pdf.text "Alice"
      Zlib::Inflate.inflate(pdf.render.b[/stream\r?\n(.*?)endstream/m, 1]).scan(/([\d.]+) Tf/).flatten
    end

    assert_equal font_sizes.call, font_sizes.call(justify: :paragraph)
  end

  def test_a_word_wider_than_the_line_leaves_its_paragraph_wrapped_line_by_line
    text = "Alice opened #{"x" * 80} and the next paragraph.\nThen Alice went on with a longer paragraph that is broken over its whole length."
    by_line = lines_of(Prawn::Document.new { bounding_box([0, cursor], width: WIDTH) { text text, align: :justify } }.render)
    by_paragraph = lines_of(Prawn::Document.new { bounding_box([0, cursor], width: WIDTH) { text text, align: :justify, justify: :paragraph } }.render)

    first_paragraph = by_line.first.index { _1.end_with?("paragraph.") }
    assert_equal by_line.first[0..first_paragraph], by_paragraph.first[0..first_paragraph]
  end

  def test_a_word_its_font_cannot_measure_past_the_end_of_a_box_raises_nothing_as_unplanned
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    broken_bold = File.join(Dir.tmpdir, "gamba-broken-bold.ttf")
    File.binwrite(broken_bold, "Alice")
    # The font with its cmap subtables moved to platform 2, which holds no Unicode cmap.
    bytes = File.binread(FONT)
    cmap = Array.new(bytes.unpack1("@4 n")) { bytes.unpack("@#{12 + (16 * _1)} a4 x4 N") }.find { _1.first == "cmap" }.last
    bytes.unpack1("@#{cmap + 2} n").times { bytes[cmap + 4 + (8 * _1), 2] = [2].pack("n") }
    unmapped_bold = File.join(Dir.tmpdir, "gamba-unmapped-bold.ttf")
    File.binwrite(unmapped_bold, bytes)
    late_words = {
      Prawn::Text::Formatted::Arranger::BadFontFamily => [FONT, "<b>Bob</b>"],
      Prawn::Errors::UnknownFont => ["Alice", "<b>Bob</b>"],
      Errno::ENOENT => ["Bob", "<b>Bob</b>"],
      Gamba::TrueType::Error => ["Carol", "<b>Bob</b>"],
      Prawn::Fonts::TTF::NoUnicodeCMap => ["Erin", "<b>Bob</b>"],
      Prawn::Errors::IncompatibleStringEncoding => ["Dave", "<b>Bob Ω</b>"],
      Prawn::Errors::PdfAViolation => ["Dave", "<b>Bob</b>", {pdf_a: true}],
      # A PDF/UA document refuses the Prawn API's untagged text: only its check on fonts is turned on.
      Prawn::Errors::PdfUaViolation => ["Dave", "<b>Bob</b>", {}, ->(pdf) { pdf.define_singleton_method(:pdf_ua?) { true } }]
    }
    late_words.each do |error, (font, late_word, document_options, setup)|
      boxed = ->(**options) do
        pdf = Prawn::Document.new(**document_options.to_h)
        pdf.font_families.update("Alice" => {normal: FONT}, "Bob" => {normal: FONT, bold: File.join(Dir.tmpdir, "missing-bold.ttf")},
          "Carol" => {normal: FONT, bold: broken_bold}, "Dave" => {normal: FONT, bold: "Helvetica-Bold"}, "Erin" => {normal: FONT, bold: unmapped_bold})
        setup&.call(pdf)
        pdf.font(font, size: 11)
        state = [pdf.font, pdf.font_size, pdf.character_spacing]
        assert_raises(error) { pdf.text late_word, inline_format: true }
        pdf.text_box "#{ALICE} And then <font size='14' character_spacing='1'>#{late_word}</font> came.", at: [0, 700], width: WIDTH, height: 30,
          align: :justify, inline_format: true, **options

        assert_equal state, [pdf.font, pdf.font_size, pdf.character_spacing], error
        pdf.render
      end

      assert_equal lines_of(boxed.call), lines_of(boxed.call(justify: :paragraph)), error
    end
  end

  def test_measuring_a_paragraph_lets_through_any_error_but_a_fonts
    pdf = Prawn::Document.new
    width_of = pdf.method(:width_of)
    pdf.define_singleton_method(:width_of) do |string, options = {}|
      raise ArgumentError, "Bob" if string.include?("Bob")

      width_of.call(string, options)
    end
    boxed = ->(**options) { pdf.text_box "#{ALICE} Bob", at: [0, 700], width: WIDTH, height: 30, align: :justify, **options }

    boxed.call
    assert_raises(ArgumentError) { boxed.call(justify: :paragraph) }
  end

  def test_text_box_and_height_of_take_it
    by_line = Prawn::Document.new.height_of(ALICE, width: 150, align: :justify)
    by_paragraph = Prawn::Document.new.height_of(ALICE, width: 150, align: :justify, justify: :paragraph)
    pdf = Prawn::Document.new
    pdf.text_box ALICE, at: [0, 700], width: 150, align: :justify, justify: :paragraph

    assert_operator (by_paragraph - by_line).abs, :<=, Prawn::Document.new.font.height * 2
    assert_equal ALICE, Gamba::PdfCheck.text_lines(pdf.render).first.join(" ").gsub("- ", "-")
  end

  def test_native_text_takes_it_and_draws_what_prawn_text_draws
    native = ->(**options) { Gamba.document { |document| document.stack { |stack| 20.times { stack.text ALICE, align: :justify, widows: 1, orphans: 1, **options } } } }
    prawn = Prawn::Document.new { 20.times { text ALICE, align: :justify, justify: :paragraph } }
    by_paragraph = lines_of(native.call(justify: :paragraph).to_s)

    assert_operator by_paragraph.size, :>, 1
    assert_equal lines_of(prawn.render), by_paragraph
    refute_equal lines_of(native.call.to_s), by_paragraph
  end

  def test_a_named_style_carries_it
    styled = Gamba.document do |document|
      document.style :body, align: :justify, justify: :paragraph
      document.text ALICE, style: :body
    end
    told = Gamba.document { |document| document.text ALICE, align: :justify, justify: :paragraph }

    assert_equal lines_of(told.to_s), lines_of(styled.to_s)
  end

  def test_an_unknown_justification_raises
    prawn = assert_raises(ArgumentError) { Prawn::Document.new.text ALICE, align: :justify, justify: :paragraphs }
    native = assert_raises(ArgumentError) { Gamba.document { _1.text ALICE, justify: :paragraphs } }

    assert_equal "justify is :paragraphs (did you mean :paragraph?): accepted justifications are :line, :paragraph", prawn.message
    assert_equal prawn.message, native.message
  end

  def test_long_paragraphs_and_words_break_in_linear_time
    Timeout.timeout(SECONDS) do
      Prawn::Document.new { text "a " * 40_000, align: :justify, justify: :paragraph }.render
      Prawn::Document.new { text "hyphenation" * 2_000, align: :justify, justify: :paragraph, hyphenate: "en" }.render
      Prawn::Document.new { text "hyphenation " * 5_000, align: :justify, justify: :paragraph, hyphenate: "en" }.render
    end
  end

  private

  def column(text, font: nil, align: :justify, **options)
    pdf = Prawn::Document.new
    pdf.font(font) if font
    pdf.bounding_box([0, pdf.cursor], width: WIDTH) { pdf.text(text, align:, **options) }
    pdf.render
  end

  def lines_of(pdf)
    Gamba::PdfCheck.text_lines(pdf)
  end

  # The widest a space of a justified line is drawn beyond its own width, in points.
  def loosest_space(pdf)
    pdf_word_spacings(pdf).max
  end

  def pdf_word_spacings(pdf)
    streams = pdf.b.scan(/stream\r?\n(.*?)endstream/m).map { Zlib::Inflate.inflate(_1.first) rescue "" } # rubocop:disable Style/RescueModifier
    streams.join.scan(/(-?\d+(?:\.\d+)?) Tw/).map { _1.first.to_f }
  end
end
