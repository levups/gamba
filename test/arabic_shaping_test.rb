# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"
require "open3"

# Arabic joining forms and ligatures from the font's GSUB, drawn with direction: :auto, against HarfBuzz's hb-shape.
class ArabicShapingTest < Minitest::Test
  FONT = File.join(Oracle::ROOT, "test/fixtures/fonts/DejaVuSans-Arabic-Subset.ttf")
  # The same font with CFF outlines: its character identifiers are glyph indices.
  CFF_FONT = File.join(Oracle::ROOT, "test/fixtures/fonts/DejaVuSans-Arabic-Subset.otf")
  LATIN_FONT = File.join(Oracle::ROOT, "test/fixtures/fonts/DejaVuSans-Subset.ttf")
  UNICODE = File.join(Oracle::ROOT, "corpus/cache/unicode")
  # The features ArabicShaping applies, the others hb-shape would also apply turned off.
  HB_FEATURES = "-ccmp,-locl,-calt,-clig,-dlig,-kern,-mark,-mkmk,-curs,-mset,-rclt,-stch"
  SENTENCES = [
    "السلام عليكم",
    "مرحبا بالعالم",
    "اللغة العربية جميلة",
    "لا إله إلا الله",
    "كتب الطالب الدرس في المكتبة",
    "قال: لأن الأمر لم يكن سهلا",
    "لآ لأ لإ لا",
    "بِسْمِ اللَّهِ الرَّحْمَٰنِ الرَّحِيمِ",
    "لَا تؤجل عمل اليوم إلى الغد",
    "عـلـم، شمس؛ نجوم؟",
    "سيّارة جديدة",
    "هذه جملة طويلة تحتوي على كلمات كثيرة مثل الاستقلال والمستشفى والتكنولوجيا",
    "ی ک گ پ چ ژ",
    "١٢٣ كتاب",
    "ب\u0300\u064Eت ل\u0301\u064Eا بِ\u0316\u0655"
  ].freeze
  FUZZ_CASES = 300

  def setup
    @file = Gamba::TrueType::File.open(FONT)
    @shaping = Gamba::TrueType::ArabicShaping.for(@file)
  end

  def test_each_letter_takes_the_form_its_neighbours_give_it
    forms = ->(text, before = nil, after = nil) { Gamba::TrueType::ArabicShaping.forms(text.codepoints, before, after) }

    assert_equal %w[init medi fina], forms.call("بيت")
    assert_equal ["isol", nil, "init", "fina"], forms.call("د بب")
    assert_equal %w[fina isol isol], forms.call("ادب", "ب".ord)
    assert_equal ["init", nil, "fina"], forms.call("بَب")
    assert_equal ["isol", nil, "isol"], forms.call("ب\u200Cب")
    assert_equal "init", forms.call("ب\u200D").first
    assert_equal ["medi"], forms.call("ب", "ب".ord, "ا".ord)
  end

  def test_glyphs_match_hb_shape
    hb_shape = hb_shape_command
    failures = SENTENCES.filter_map do |sentence|
      ours = @shaping.shape(sentence.codepoints).map(&:first).reverse
      out, status = Open3.capture2(*hb_shape, "--features=#{HB_FEATURES}", FONT, sentence)
      assert_predicate status, :success?
      theirs = out.strip.delete("[]").split("|").map { Integer(_1) }
      "#{sentence}: #{ours.inspect}, hb-shape #{theirs.inspect}" unless ours == theirs
    end

    assert_empty failures
  end

  def test_a_ligature_stands_for_its_characters_and_forms_for_their_letter
    clusters = @shaping.shape("لا بيت".codepoints)

    assert_equal [["ل".ord, "ا".ord], " ".ord, "ب".ord, "ي".ord, "ت".ord], clusters.map { _1[1] }
    refute_equal @file.glyph_by_code["ب".ord], clusters[2].first
    assert clusters.all? { |glyph, _codes| glyph < @file.glyph_count }
  end

  def test_a_font_without_arab_features_draws_isolated_letters
    assert_nil Gamba::TrueType::ArabicShaping.for(Gamba::TrueType::File.open(LATIN_FONT))
    assert_equal trace(LATIN_FONT, "بيت", direction: :rtl), trace(LATIN_FONT, "بيت", direction: :auto)
  end

  def test_auto_joins_letters_and_rtl_keeps_prawns_drawing
    joined = trace(FONT, "بيت", direction: :auto)
    isolated = trace(FONT, "بيت", direction: :rtl)

    assert_equal isolated.map(&:first), joined.map(&:first)
    refute_equal isolated, joined
    assert_equal isolated, trace(FONT, "بيت", direction: :rtl, font_options: {features: %i[liga]})
  end

  def test_letters_join_across_fragments
    plain = trace(FONT, [{text: "مرحبا"}], direction: :auto)
    split = trace(FONT, [{text: "مر"}, {text: "حب", color: "FF0000"}, {text: "ا"}], direction: :auto)

    assert_equal plain, split
  end

  def test_justified_joined_lines_span_the_box
    text = [{text: "كتب الطالب الدرس في المكت"}, {text: "بة الكبيرة ", color: "FF0000"}, {text: "مع أصدقائه في المساء " * 4}]
    [FONT, CFF_FONT].each do |font|
      pdf = Prawn::Document.new(margin: 0)
      pdf.font font
      pdf.bounding_box([100, pdf.bounds.top], width: 300) { pdf.formatted_text text, direction: :auto, align: :justify }
      lines = glyphs(pdf.render).group_by { _1[4] }.values

      assert_operator lines.size, :>, 2
      lines[0..-2].each do |line|
        assert_in_delta 100, line.map { _1[2] }.min, 0.05, font
        assert_in_delta 400, line.map { _1[2] + (_1[3] * 12) }.max, 0.05, font
      end
    end
  end

  def test_a_joined_line_aligns_on_its_joined_width
    pdf = Prawn::Document.new(margin: 0)
    pdf.font FONT
    pdf.formatted_text [{text: "مر"}, {text: "حب", color: "FF0000"}, {text: "ا"}], direction: :auto
    rightmost = glyphs(pdf.render).max_by { _1[2] }

    assert_in_delta pdf.bounds.width, rightmost[2] + (rightmost[3] * 12), 0.01
  end

  def test_extracted_text_is_the_typed_text
    pdf = Prawn::Document.new
    pdf.font FONT
    pdf.text "السلام عليكم لا إله إلا الله", direction: :auto

    assert_equal "السلام عليكم لا إله إلا الله", pdftotext(pdf.render)
  end

  def test_an_override_draws_arabic_left_to_right_in_reading_order
    drawn = trace(FONT, "\u202Dبيت\u202C", direction: :auto).map(&:first)

    assert_equal %w[ب ي ت], drawn.grep(/\p{Arabic}/)
  end

  def test_an_override_shapes_arabic_as_hb_shape_does_left_to_right
    command = hb_shape_command - ["--no-glyph-names"]
    ["بيت", "بَ لَا", "لا إله"].each do |text|
      out, status = Open3.capture2(*command, "--direction=ltr", "--features=#{HB_FEATURES}", CFF_FONT, text)
      assert_predicate status, :success?
      pdf = Prawn::Document.new
      pdf.font CFF_FONT
      pdf.text "\u202D#{text}\u202C", direction: :auto
      drawn = with_pdf(pdf.render) { Open3.capture2("mutool", "trace", _1).first.scan(/<g unicode="[^"]*" glyph="([^"]*)"/).flatten }

      assert_equal out.strip.delete("[]").split("|"), drawn - [".notdef"], text
    end
  end

  def test_letters_do_not_join_across_an_override
    isolated = ->(text) { glyph_names(CFF_FONT, text) }
    beh = isolated.call("ب")

    assert_equal beh * 2, isolated.call("ب\u202Dب\u202C")
    assert_equal beh * 2, isolated.call("\u202Dب\u202Cب")
  end

  def test_copied_text_from_a_cff_font_is_the_typed_text
    typed = ["لَا لًا لُا", "لأ لإ", "بَ لَا", "لَا إِلَٰهَ إِلَّا اللَّهُ", "السلام عليكم"]
    pdf = Prawn::Document.new
    pdf.font CFF_FONT
    typed.each { pdf.text _1, direction: :auto }

    assert_equal typed, pdftotext(pdf.render).lines.map(&:strip).reject(&:empty?)
  end

  def test_harakat_extract_in_the_order_they_were_typed
    ["لَا إِلَٰهَ إِلَّا اللَّهُ", "ربِّ"].each do |typed|
      pdf = Prawn::Document.new
      pdf.font FONT
      pdf.text typed, direction: :auto

      assert_equal typed, pdftotext(pdf.render)
    end
  end

  def test_marks_sort_by_combining_class_with_modifier_marks_first
    cmap = @file.glyph_by_code
    clusters = @shaping.shape("ب\u0650\u0655".codepoints)

    assert_equal [cmap[0x0655], cmap[0x0650]], clusters.drop(1).map(&:first)
    assert_equal [0x0650, 0x0655], clusters.drop(1).map { _1[1] }
  end

  def test_without_gdef_a_haraka_between_lam_and_alef_still_ligates
    file = Gamba::TrueType::File.new(rename_table(File.binread(FONT), "GDEF", "XDEF"))
    clusters = Gamba::TrueType::ArabicShaping.for(file).shape("لَا".codepoints)

    assert_equal ["ل".ord, "َ".ord], clusters.first[1]
    assert_equal 2, clusters.size
  end

  def test_the_required_feature_applies_to_every_letter
    init = @shaping.shape("بب".codepoints).first.first
    file = Gamba::TrueType::File.new(require_feature(File.binread(FONT), "init"))

    assert_equal init, Gamba::TrueType::ArabicShaping.for(file).shape("ب".codepoints).first.first
  end

  def test_a_font_without_an_arab_script_uses_its_default_one
    %w[DFLT dflt].each do |tag|
      file = Gamba::TrueType::File.new(rename_script(File.binread(FONT), "arab", tag))

      assert_equal @shaping.shape("بيت".codepoints), Gamba::TrueType::ArabicShaping.for(file).shape("بيت".codepoints), tag
    end
  end

  def test_a_corrupt_gsub_or_gdef_never_raises
    random = Random.new(Integer(ENV.fetch("FONT_FUZZ_SEED", "42")))
    bytes = File.binread(FONT)
    tables = %w[GSUB GDEF].map { table_range(bytes, _1) }
    FUZZ_CASES.times do
      corrupt = bytes.dup
      range = tables.sample(random:)
      random.rand(1..8).times { corrupt.setbyte(random.rand(range), random.rand(256)) }
      file = Gamba::TrueType::File.new(corrupt)
      shaping = Gamba::TrueType::ArabicShaping.for(file)
      next unless shaping

      shaping.shape(SENTENCES.sample(random:).codepoints).each { |glyph, _codes| assert_operator glyph, :<, file.glyph_count }
    end
  end

  def test_the_data_file_is_built_from_the_unicode_files
    skip CORPUS_MISSING_MESSAGE unless File.exist?(File.join(UNICODE, "DerivedJoiningType.txt"))

    built, status = Open3.capture2(RbConfig.ruby, File.join(Oracle::ROOT, "script/build_joining_data.rb"), UNICODE)

    assert_predicate status, :success?
    assert_equal File.read(Gamba::TrueType::ArabicShaping::DATA_FILE), built, "run script/build_joining_data.rb > data/unicode/joining.txt"
  end

  private

  # hb-shape compares glyphs: a missing one skips locally, and fails in CI, which installs it.
  def hb_shape_command
    unless system("which hb-shape", out: File::NULL)
      ENV["CI"] ? flunk("hb-shape is not installed: CI installs it, see .github/workflows/ci.yml") : skip("hb-shape is not installed (brew install harfbuzz)")
    end
    ["hb-shape", "--no-positions", "--no-clusters", "--no-glyph-names"]
  end

  # Each glyph drawn, from left to right: its character, advance and position.
  def trace(font, text, direction:, font_options: {})
    pdf = Prawn::Document.new(margin: 0)
    pdf.font font, font_options
    text.is_a?(Array) ? pdf.formatted_text(text, direction:) : pdf.text(text, direction:)
    glyphs(pdf.render).sort_by { _1[2] }
  end

  def glyphs(pdf)
    with_pdf(pdf) do |path|
      out, status = Open3.capture2("mutool", "trace", path)
      assert_predicate status, :success?
      out.scan(/<g unicode="([^"]*)" glyph="[^"]*" x="([^"]*)" y="([^"]*)" adv="([^"]*)"/).map do |unicode, x, y, advance|
        [unicode, Float(advance).round(4), Float(x).round(2), Float(advance), Float(y)]
      end
    end
  end

  # The glyphs drawn with direction: :auto, in drawing order.
  def glyph_names(font, text)
    pdf = Prawn::Document.new
    pdf.font font
    pdf.text text, direction: :auto
    with_pdf(pdf.render) { Open3.capture2("mutool", "trace", _1).first.scan(/<g unicode="[^"]*" glyph="([^"]*)"/).flatten }
  end

  def pdftotext(pdf)
    with_pdf(pdf) do |path|
      out, status = Open3.capture2("pdftotext", "-enc", "UTF-8", path, "-")
      assert_predicate status, :success?
      out.force_encoding(Encoding::UTF_8).delete("‪-‮").strip
    end
  end

  def with_pdf(pdf)
    Tempfile.create(["arabic", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.flush
      yield file.path
    end
  end

  def rename_table(bytes, from, to)
    bytes = bytes.dup
    index = (0...bytes.unpack1("@4 n")).find { bytes.unpack1("@#{12 + (_1 * 16)} a4") == from }
    bytes[12 + (index * 16), 4] = to
    bytes
  end

  # The GSUB ScriptList's records: [tag, offset of the record, offset of the list].
  def script_records(bytes)
    gsub = table_range(bytes, "GSUB").first
    script_list = gsub + bytes.unpack1("@#{gsub + 4} n")
    Array.new(bytes.unpack1("@#{script_list} n")) { [bytes.unpack1("@#{script_list + 2 + (_1 * 6)} a4"), script_list + 2 + (_1 * 6), script_list] }
  end

  def rename_script(bytes, from, to)
    bytes = bytes.dup
    bytes[script_records(bytes).find { _1.first == from }[1], 4] = to
    bytes
  end

  # Makes the feature with this tag the arab default language system's required feature.
  def require_feature(bytes, tag)
    bytes = bytes.dup
    gsub = table_range(bytes, "GSUB").first
    _tag, record, script_list = script_records(bytes).find { _1.first == "arab" }
    script = script_list + bytes.unpack1("@#{record + 4} n")
    language = script + bytes.unpack1("@#{script} n")
    feature_list = gsub + bytes.unpack1("@#{gsub + 6} n")
    feature_index = (0...bytes.unpack1("@#{feature_list} n")).find { bytes.unpack1("@#{feature_list + 2 + (_1 * 6)} a4") == tag }
    bytes[language + 2, 2] = [feature_index].pack("n")
    bytes
  end

  def table_range(bytes, tag)
    count = bytes.unpack1("@4 n")
    record = (0...count).map { bytes.unpack("@#{12 + (_1 * 16)} a4 N N N") }.find { _1.first == tag }
    record[2]...(record[2] + record[3])
  end
end
