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
    assert_raises(ArgumentError) { native_lines(lang: "ja", text: {hyphenate: true}) }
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
    assert_raises(ArgumentError) { native_table_lines(lang: "ja", table: {cell: {hyphenate: true}}) }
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

  def test_a_table_checks_the_hyphenate_of_the_default_style_as_a_text_does
    document = Gamba.document
    document.style(:default, hyphenate: "ja")
    text_error = assert_raises(ArgumentError) { document.text("Hello") }
    table_error = assert_raises(ArgumentError) { document.table([{text: "Hello"}]) }

    assert_equal text_error.message, table_error.message
  end

  # A column narrower than a syllable and its hyphen breaks the syllable by letter rather than end it unmarked.
  def test_a_break_where_the_patterns_allow_always_shows_its_hyphen
    pdf = Prawn::Document.new
    width = pdf.width_of("hy") + 1
    pdf.bounding_box([0, pdf.cursor], width:) { pdf.text("hyphenation", hyphenate: "en") }
    lines = extracted_text(pdf.render).lines.map(&:chomp)
    breaks = Gamba::Hyphenation.for("en").breaks("hyphenation")
    position = 0

    assert_equal "hyphenation", lines.join.delete("­")
    lines[0...-1].each do |line|
      position += line.delete("­").length
      assert line.end_with?("­"), "#{lines.inspect} ends a line unmarked at #{position}" if breaks.include?(position)
    end
  end

  private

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
