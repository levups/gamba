# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# hyphenate: breaks words at the end of a line where the TeX patterns of their language allow, with a soft hyphen
# that text extraction gives back as one. Off by default in Prawn's API, whose pages it would move.
class HyphenationTest < Minitest::Test
  FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")
  ENGLISH = "Typographers have long known that hyphenation evens the spacing of justified paragraphs set in narrow " \
    "columns, where unbreakable words otherwise leave conspicuous rivers of whitespace between neighbouring words."

  def test_each_shipped_language_breaks_its_words
    {
      "en" => ["hyphenation", "hy-phen-ation"], "fr" => ["typographie", "ty-po-gra-phie"],
      "de" => ["Silbentrennung", "Sil-ben-tren-nung"], "es" => ["extraordinario", "ex-tra-or-di-na-rio"],
      "it" => ["tipografia", "ti-po-gra-fia"], "nl" => ["woordafbreking", "woord-af-bre-king"]
    }.each do |language, (word, expected)|
      assert_equal expected, hyphenated(language, word), language
    end
  end

  def test_exceptions_override_the_patterns_and_the_minimums_hold
    english = Gamba::Hyphenation.for("en")

    assert_equal "as-so-ciate", hyphenated("en", "associate")
    assert_equal "present", hyphenated("en", "present")
    assert_equal [2, 3], [english.left_minimum, english.right_minimum]
    assert(%w[hyphenation extraordinary responsibilities].all? { |word| english.breaks(word).all? { _1 >= 2 && word.length - _1 >= 3 } })
  end

  def test_a_french_elision_is_broken_after_its_apostrophe_only
    assert_equal "l’ab-réac-tion", hyphenated("fr", "l’abréaction")
  end

  def test_numbers_addresses_paths_and_hyphenated_words_stay_whole
    text = "example.com alice@example.com /usr/hyphenation 12hyphenation well-hyphenation hy­phenation"

    assert_equal text, Gamba::Hyphenation.for("en").hyphenate(text)
  end

  def test_a_language_tag_takes_its_language_patterns_and_other_languages_raise
    assert_same Gamba::Hyphenation.for("fr"), Gamba::Hyphenation.for("fr-CA")
    assert Gamba::Hyphenation.supports?("EN-gb")
    refute Gamba::Hyphenation.supports?(nil)
    error = assert_raises(ArgumentError) { Gamba::Hyphenation.for("ja") }
    assert_equal 'hyphenate is "ja": give one of "de", "en", "es", "fr", "it", "nl", or a tag such as "en-GB"', error.message
  end

  def test_a_word_thousands_of_letters_long_is_hyphenated_in_one_pass
    word = "hyphenation" * 2_000

    assert_operator Gamba::Hyphenation.for("en").breaks(word).size, :>, 2_000
  end

  def test_a_standard_font_breaks_lines_inside_words_and_extracts_soft_hyphens
    plain = narrow_column(ENGLISH)
    hyphenated = narrow_column(ENGLISH, hyphenate: "en")

    refute_includes plain, "­"
    assert_match(/­$/, hyphenated)
    assert_equal ENGLISH, hyphenated.gsub("­\n", "").split.join(" ")
    assert_operator hyphenated.lines.size, :<, plain.lines.size
  end

  def test_a_true_type_font_extracts_soft_hyphens
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    french = "La typographie française exige une hyphénation soignée : les colonnes étroites deviennent irrégulières " \
      "lorsque les mots extraordinairement longs ne peuvent pas être coupés."
    extracted = narrow_column(french, font: FONT, hyphenate: "fr")

    assert_match(/­$/, extracted)
    assert_equal french, extracted.gsub("­\n", "").split.join(" ")
  end

  def test_hyphenate_true_takes_the_document_language
    pdf = Prawn::Document.new(lang: "en")

    assert_equal hyphenated_lines(Prawn::Document.new, hyphenate: "en"), hyphenated_lines(pdf, hyphenate: true)
    error = assert_raises(ArgumentError) { Prawn::Document.new.text(ENGLISH, hyphenate: true) }
    assert_includes error.message, "hyphenate: true hyphenates in the document's lang:"
  end

  def test_text_breaking_no_word_is_written_byte_for_byte_as_without_hyphenate
    plain = Prawn::Document.new(info: {}) { text "Hello alice" }.render
    hyphenated = Prawn::Document.new(info: {}) { text "Hello alice", hyphenate: "en" }.render

    assert_equal plain, hyphenated
  end

  def test_native_text_is_hyphenated_in_its_language_unless_told_not_to
    in_english = native_lines(lang: "en")

    assert(in_english.any? { _1.end_with?("­") })
    assert_equal in_english, native_lines(text: {lang: "en"})
    assert_equal in_english, native_lines(text: {hyphenate: "en"})
    refute(native_lines.any? { _1.end_with?("­") })
    refute(native_lines(lang: "en", text: {hyphenate: false}).any? { _1.end_with?("­") })
    refute(native_lines(lang: "ja").any? { _1.end_with?("­") })
    refute(native_lines(lang: "ja", text: {hyphenate: true}).any? { _1.end_with?("­") })
    assert_raises(ArgumentError) { Gamba.document.text("Hello", hyphenate: "ja") }
  end

  def test_a_prawn_table_hyphenates_its_cells_only_when_asked
    plain = table_lines(Prawn::Document.new)
    hyphenated = table_lines(Prawn::Document.new, cell_style: {hyphenate: "en"})

    refute(plain.any? { _1.end_with?("­") })
    assert(hyphenated.any? { _1.end_with?("­") })
    assert_equal ENGLISH, hyphenated.join("\n").gsub("­\n", "").split.join(" ")
    assert_equal hyphenated, table_lines(Prawn::Document.new(lang: "en"), cell_style: {hyphenate: true})
    assert_equal hyphenated, table_lines(Prawn::Document.new, cell_style: {inline_format: true, hyphenate: "en"})
  end

  # A cell's widths are those of its text on one line, where no word breaks: hyphenation only changes how a
  # narrower column wraps it, and so its height.
  def test_a_cell_is_as_wide_as_without_hyphenation
    pdf = Prawn::Document.new
    plain = pdf.make_table([["hyphenation", ENGLISH]])
    hyphenated = pdf.make_table([["hyphenation", ENGLISH]], cell_style: {hyphenate: "en"})

    assert_equal [plain.cells.min_width, plain.cells.max_width], [hyphenated.cells.min_width, hyphenated.cells.max_width]
    assert_equal plain.column_widths, hyphenated.column_widths
  end

  # A column as wide as its words on one line keeps them there: the wrap measures them as the column did.
  def test_a_cell_at_its_natural_width_breaks_no_word
    rows = [["hyphenation", "extraordinary responsibilities"], ["typography", "internationalization"]]
    fonts = [nil, *(FONT if File.exist?(FONT))]

    fonts.product([false, true]).each do |font, kerning|
      plain, hyphenated = [{}, {hyphenate: "en"}].map do |hyphenate|
        Prawn::Document.new(info: {}) do
          font(font) if font
          table(rows, cell_style: {kerning:, **hyphenate})
        end.render
      end

      assert_equal plain, hyphenated, [font, kerning].inspect
    end
  end

  # Its ligatures and kerning on, a font registered in Gamba's API measures a cell as it wraps it.
  def test_a_native_table_in_a_registered_font_breaks_no_word_its_columns_hold
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    plain, hyphenated = [{hyphenate: false}, {}].map do |cell|
      document = Gamba.document(lang: "en")
      document.register_font("DejaVu", normal: FONT)
      document.style(:default, font: "DejaVu")
      document.table([{name: "hyphenation", note: "extraordinary responsibilities"}], columns: {name: {width: 120}, note: {width: 320}},
        header: false, cell:)
      document.to_s
    end

    assert_equal plain, hyphenated
  end

  def test_a_native_table_hyphenates_its_cells_in_its_language_unless_told_not_to
    in_english = native_table_lines(lang: "en")

    assert(in_english.any? { _1.end_with?("­") })
    assert_equal in_english, native_table_lines(table: {lang: "en"})
    assert_equal in_english, native_table_lines(table: {cell: {hyphenate: "en"}})
    refute(native_table_lines.any? { _1.end_with?("­") })
    refute(native_table_lines(lang: "en", table: {cell: {hyphenate: false}}).any? { _1.end_with?("­") })
    refute(native_table_lines(lang: "en", default: {hyphenate: false}).any? { _1.end_with?("­") })
    refute(native_table_lines(lang: "ja", table: {cell: {hyphenate: true}}).any? { _1.end_with?("­") })
    assert_raises(ArgumentError) { Gamba.document.table([{text: "Hello"}], cell: {hyphenate: "ja"}) }
  end

  # A header's titles, made from the columns' Symbols, are US-ASCII.
  def test_a_native_table_hyphenates_its_header
    document = Gamba.document(page_size: [100, 400], lang: "en")
    document.table([{internationalization: "alice"}])

    assert_equal "hy­phen­ation", Gamba::Hyphenation.for("en").hyphenate(+"hyphenation".encode(Encoding::US_ASCII))
    assert_match(/\A[[:alpha:]]+­\z/, extracted_text(document.to_s).lines.first.chomp)
  end

  def test_a_table_takes_the_language_of_its_containers
    in_english = native_table_lines(lang: "en")

    assert_equal in_english, native_table_lines(stack: {lang: "en"})
    assert_equal in_english, native_table_lines(lang: "fr", stack: {lang: "en"})
    refute(native_table_lines(lang: "en", stack: {lang: "ja"}).any? { _1.end_with?("­") })
  end

  def test_a_table_takes_the_language_of_the_default_style_after_its_containers
    in_english = native_table_lines(lang: "en")

    assert_equal in_english, native_table_lines(default: {lang: "en", hyphenate: true})
    assert_equal in_english, native_table_lines(default: {lang: "fr"}, stack: {lang: "en"})
  end

  def test_hyphenate_true_in_a_styling_block_takes_the_language_of_the_table
    assert_equal native_table_lines(lang: "en"), native_table_lines(table: {lang: "en", cell: {hyphenate: false}}) { |table| table.cells.hyphenate = true }
  end

  def test_a_text_takes_the_language_of_its_containers_before_the_default_style
    in_english = native_lines(lang: "en")

    assert_equal in_english, native_lines(stack: {lang: "en"})
    assert_equal in_english, native_lines(lang: "fr", stack: {lang: "en"})
    assert_equal in_english, native_lines(default: {lang: "fr"}, stack: {lang: "en"})
    assert_equal in_english, native_lines(default: {lang: "en"})
    grid = Gamba.document(page_size: [222, 600])
    grid.grid(columns: 1, lang: "en") { |box| box.text(ENGLISH) }
    assert_equal in_english, extracted_text(grid.to_s).lines.map(&:chomp)
    refute(native_lines(lang: "en", stack: {lang: "ja"}).any? { _1.end_with?("­") })
  end

  def test_an_empty_hyphenate_raises_the_validation_error
    assert_raises(ArgumentError) { Gamba::Hyphenation.for("") }
    refute Gamba::Hyphenation.supports?("")
    error = assert_raises(ArgumentError) { Gamba.document.text("Hello", hyphenate: "") }
    assert_includes error.message, 'hyphenate is ""'
  end

  # Checked at the table call, as a text's is, even inside a stack laid out later.
  def test_a_table_checks_the_hyphenate_of_the_default_style_as_a_text_does
    document = Gamba.document
    document.style(:default, hyphenate: "ja")
    document.stack do |box|
      text_error = assert_raises(ArgumentError) { box.text("Hello") }
      table_error = assert_raises(ArgumentError) { box.table([{text: "Hello"}]) }

      assert_equal text_error.message, table_error.message
    end
  end

  def test_hyphenate_true_raises_only_for_a_lang_of_the_box_own_or_no_language_at_all
    error = assert_raises(ArgumentError) { native_lines(text: {lang: "ja", hyphenate: true}) }
    assert_includes error.message, 'in its own lang: "ja", and no patterns ship for it'
    error = assert_raises(ArgumentError) { native_table_lines(table: {lang: "ja", cell: {hyphenate: true}}) }
    assert_includes error.message, 'a table in its own lang: "ja"'
    error = assert_raises(ArgumentError) { native_lines(text: {hyphenate: true}) }
    assert_includes error.message, "neither it, its containers, the :default style nor the document has a lang:"

    [{lang: "ja"}, {stack: {lang: "ja"}}, {default: {lang: "ja"}}].each do |options|
      refute(native_lines(text: {hyphenate: true}, **options).any? { _1.end_with?("­") }, options.inspect)
      refute(native_table_lines(table: {cell: {hyphenate: true}}, **options).any? { _1.end_with?("­") }, options.inspect)
    end
  end

  def test_style_default_is_the_same_as_no_style
    assert_equal native_lines(default: {lang: "fr"}, stack: {lang: "en"}), native_lines(default: {lang: "fr"}, stack: {lang: "en"}, text: {style: :default})
    assert_equal native_lines(lang: "en"), native_lines(lang: "en", text: {style: :default})
  end

  def test_hyphenate_true_set_in_a_styling_block_is_the_table_language_at_once
    seen = nil
    native_table_lines(table: {lang: "en"}) do |table|
      table.cells.hyphenate = true
      seen = table.cells[0, 0].hyphenate
    end

    assert_equal "en", seen
  end

  # A text whose lang: comes from the :default style, in a container with a lang: of its own, is tagged without
  # one, so that it reads in the container's language, the language it is hyphenated in.
  def test_a_text_is_tagged_in_the_language_it_is_hyphenated_in
    styles = Gamba::Layout::Styles.new(Prawn::Document.new, [])
    styles.define(:default, {lang: "fr"})
    stack = Gamba::Layout::Stack.new(styles, lang: "en")
    stack.text("Hello")
    stack.text("Hallo", lang: "de")
    alone = Gamba::Layout::Text.new(**styles.text_arguments("Hello", nil, {}))

    assert_equal [nil, "de"], stack.instance_variable_get(:@children).map(&:lang)
    assert_equal "fr", alone.lang
  end

  # A column narrower than a syllable and its hyphen breaks the syllable between letters rather than end it
  # unmarked; only a column narrower than one letter and a hyphen ends a line at a break without one. No line is
  # a lone hyphen.
  def test_no_line_ends_unmarked_at_a_break_nor_holds_a_lone_hyphen_at_any_width
    assert_includes Gamba::Hyphenation.for("en").breaks("anticipation").each_cons(2).map { _2 - _1 }, 1
    [7, *(8..60).step(3)].each { |width| assert_hyphen_at_every_break("anticipation", "en", width) }
  end

  # A syllable ending with a letter and a combining mark moves them together.
  def test_a_decomposed_letter_moves_to_the_next_line_whole
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    word = "décider".unicode_normalize(:nfd)
    width = Prawn::Document.new.tap { _1.font(FONT) }.width_of(word[0, 3]) + 0.5

    assert_equal "dé-ci-der", Gamba::Hyphenation.for("fr").hyphenate(word).unicode_normalize(:nfc).tr("­", "-")
    [width, width + 1, 9, 12].each { assert_hyphen_at_every_break(word, "fr", _1, font: FONT) }
  end

  def test_a_cell_hash_keeps_its_own_hyphenate
    hyphenate_by_cell = nil
    document = Gamba.document(lang: "fr")
    document.stack(lang: "ja") do |box|
      row = {text: {content: ENGLISH, hyphenate: "de"}, note: {content: ENGLISH, hyphenate: true}, other: ENGLISH, unset: {content: ENGLISH, hyphenate: nil}}
      box.table([row], header: false, cell: {hyphenate: "en"}) do |table|
        hyphenate_by_cell = (0..3).map { table.cells[0, _1].hyphenate }
      end
    end

    assert_equal ["de", false, "en", "en"], hyphenate_by_cell
  end

  def test_an_explicit_nil_lang_cancels_the_default_style_lang
    refute(native_lines(default: {lang: "en"}, text: {lang: nil}).any? { _1.end_with?("­") })
  end

  def test_a_table_is_tagged_in_the_language_its_cells_are_hyphenated_in
    styles = Gamba::Layout::Styles.new(Prawn::Document.new, [])
    styles.define(:default, {lang: "fr"})
    stack = Gamba::Layout::Stack.new(styles, lang: "en")
    stack.table([{name: "alice"}])

    assert_equal "fr", Gamba::Layout::Table.new([{name: "alice"}], nil, styles).lang
    assert_nil stack.instance_variable_get(:@children).first.lang
    assert_equal "de", Gamba::Layout::Table.new([{name: "alice"}], nil, styles, lang: "de").lang
  end

  def test_the_text_a_box_gives_back_keeps_its_soft_hyphens_and_zero_width_spaces
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    excess = ->(text) { Prawn::Document.new.tap { _1.font FONT }.text_box("alice\n#{text}", at: [0, 700], width: 70, height: 16) }

    ["Ex­tra­or­di­nary carol", "over​flow​ing carol"].each { |text| assert_equal text, excess.call(text) }
  end

  def test_the_text_a_box_gives_back_keeps_right_to_left_text_in_reading_order
    excess = Prawn::Document.new.formatted_text_box([{text: "alice\n"}, {text: "abc def", direction: :rtl}, {text: " carol"}],
      at: [0, 700], width: 70, height: 16)

    assert_equal "abc def carol", excess.sum("") { _1[:text] }
  end

  private

  # Every line but the last that ends where the patterns allow a break shows its hyphen, unless it holds a single
  # letter too wide for one.
  def assert_hyphen_at_every_break(word, language, width, font: nil)
    pdf = Prawn::Document.new
    pdf.font(font) if font
    pdf.bounding_box([0, pdf.cursor], width:) { pdf.text(word, hyphenate: language) }
    lines = extracted_text(pdf.render).lines.map { _1.chomp.unicode_normalize(:nfc) }
    composed = word.unicode_normalize(:nfc)
    breaks = Gamba::Hyphenation.for(language).breaks(composed)

    assert_equal composed, lines.join.delete("­"), "#{lines.inspect} at #{width} pt"
    refute_includes lines, "­", "#{lines.inspect} at #{width} pt"
    position = 0
    lines[0...-1].each do |line|
      letters = line.delete("­")
      position += letters.length
      next unless breaks.include?(position) && !line.end_with?("­")

      assert_equal 1, letters.length, "#{lines.inspect} ends a line unmarked at #{position}, #{width} pt wide"
      assert_operator pdf.width_of("#{letters.unicode_normalize(:nfd)}-"), :>, width, "#{lines.inspect} at #{width} pt"
    end
  end

  def table_lines(pdf, **options)
    pdf.table([[ENGLISH]], column_widths: [150], **options)
    extracted_text(pdf.render).lines.map(&:chomp)
  end

  def native_table_lines(table: {}, default: nil, stack: nil, **options, &styling)
    document = Gamba.document(page_size: [222, 600], **options)
    document.style(:default, **default) if default
    if stack
      document.stack(**stack) { |box| box.table([{text: ENGLISH}], header: false, **table, &styling) }
    else
      document.table([{text: ENGLISH}], header: false, **table, &styling)
    end
    extracted_text(document.to_s).lines.map(&:chomp)
  end

  def hyphenated(language, word)
    Gamba::Hyphenation.for(language).hyphenate(word).tr("­", "-")
  end

  def narrow_column(text, font: nil, **options)
    pdf = Prawn::Document.new
    pdf.font(font) if font
    pdf.bounding_box([0, pdf.cursor], width: 150) { pdf.text(text, align: :justify, **options) }
    extracted_text(pdf.render)
  end

  def hyphenated_lines(pdf, **options)
    pdf.bounding_box([0, pdf.cursor], width: 150) { pdf.text(ENGLISH, **options) }
    extracted_text(pdf.render)
  end

  def native_lines(text: {}, default: nil, stack: nil, **options)
    document = Gamba.document(page_size: [222, 600], **options)
    document.style(:default, **default) if default
    if stack
      document.stack(**stack) { |box| box.text(ENGLISH, **text) }
    else
      document.text(ENGLISH, **text)
    end
    extracted_text(document.to_s).lines.map(&:chomp)
  end

  def extracted_text(pdf)
    Gamba::PdfCheck.with_path(pdf) do |path|
      Oracle.mutool("draw", "-F", "txt", "-o", "-", path).force_encoding(Encoding::UTF_8).strip
    end
  end
end
