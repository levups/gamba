# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# A variable TrueType font draws as the static font of the position asked. The fixtures are subsets of Inter 4 (SIL
# Open Font License, in Inter-OFL.txt): Inter-Variable-Subset.ttf from the variable font, Inter-SemiBold-Subset.otf
# from the foundry's own SemiBold, both cut with fontTools' pyftsubset to the characters these tests draw.
class VariableFontTest < Minitest::Test
  FIXTURES = File.join(__dir__, "fixtures/fonts")
  VARIABLE = File.join(FIXTURES, "Inter-Variable-Subset.ttf")
  SEMIBOLD = File.join(FIXTURES, "Inter-SemiBold-Subset.otf")
  TEXT = "Sphinx of black quartz, judge my vow! Avocado, café € 0123456789 ÀÉÎÕÜ"
  # The mean difference of a pixel's grey level, out of 255, between two renderings of TEXT: the outlines are the
  # same, cubic in the foundry's font and quadratic in the variable one, so their edges are smoothed a little apart.
  # The default instance, Regular, is 16 to 17 away from the SemiBold; wght 580 and 620, 7 and 6.
  SAME_DRAWING_MEAN_DIFFERENCE = 1.5

  # fontTools' instancer (4.69.1, `instancer.instantiateVariableFont`) gives these advances and bounds, é being a
  # composite glyph.
  def test_glyphs_and_advances_move_as_fonttools_moves_them
    expected = {
      333 => {"H" => [1518, [192, 0, 1326, 1490]], "o" => [1219, [110, -24, 1109, 1132]], "é" => [1189, [110, -24, 1084, 1558]]},
      600 => {"H" => [1527, [150, 0, 1377, 1490]], "o" => [1247, [89, -23, 1158, 1132]], "é" => [1211, [89, -23, 1126, 1567]]},
      900 => {"H" => [1536, [96, 0, 1440, 1490]], "o" => [1280, [62, -20, 1218, 1132]], "é" => [1242, [62, -20, 1184, 1582]]}
    }
    expected.each do |weight, metrics_by_character|
      file = Gamba::TrueType::File.new(File.binread(VARIABLE), variations: {wght: weight})
      metrics_by_character.each do |character, (advance, bounds)|
        glyph = file.glyph_by_code[character.ord]

        assert_equal [advance, bounds], [file.advance_widths[glyph], file.glyph_data(glyph).unpack("@2 s>4")], "#{character} at wght #{weight}"
      end
    end
  end

  def test_an_instance_draws_like_the_foundrys_static_font_in_mupdf_and_poppler
    static = draw(SEMIBOLD)
    instance = draw(VARIABLE, variations: {wght: 600})

    assert_equal characters(static), characters(instance)
    %i[rasterize rasterize_with_poppler].each do |rasterizer|
      assert_operator mean_difference(static, instance, rasterizer), :<, SAME_DRAWING_MEAN_DIFFERENCE, rasterizer
      assert_operator mean_difference(static, draw(VARIABLE), rasterizer), :>, 10 * SAME_DRAWING_MEAN_DIFFERENCE, rasterizer
    end
  end

  def test_a_named_instance_is_its_position
    assert_equal draw(VARIABLE, variations: {wght: 600}), draw(VARIABLE, instance: "SemiBold")
    assert_equal draw(VARIABLE, variations: {wght: 700}), draw(VARIABLE, instance: "SemiBold", variations: {wght: 700})
  end

  def test_a_value_past_an_axis_is_clamped_to_it
    assert_equal draw(VARIABLE, variations: {wght: 900}), draw(VARIABLE, variations: {wght: 2000})
    assert_equal draw(VARIABLE, variations: {wght: 100}), draw(VARIABLE, variations: {"wght" => 10})
  end

  def test_the_embedded_font_is_named_after_its_instance
    assert_equal ["Inter-SemiBold", "Inter_650wght"], [{wght: 600}, {wght: 650}].map { font_names(draw(VARIABLE, variations: _1)) }.flatten
  end

  def test_a_document_embeds_each_instance_it_uses
    pdf = Prawn::Document.new do
      font(VARIABLE, variations: {wght: 300}) { text "alice" }
      font(VARIABLE, variations: {wght: 800}) { text "alice" }
      font(VARIABLE) { text "alice" }
    end.render

    assert_equal %w[Inter-Light Inter-ExtraBold Inter-Regular], font_names(pdf)
  end

  def test_the_native_api_registers_instances_as_faces
    pdf = Gamba.document do |document|
      document.register_font "Inter", normal: {file: VARIABLE, variations: {wght: 400}}, bold: {file: VARIABLE, instance: "Bold"}
      document.style :default, font: "Inter"
      document.text "Avocado"
      document.text "Avocado", weight: :bold
    end.to_s

    assert_equal %w[Inter-Regular Inter-Bold], font_names(pdf)
    error = assert_raises(ArgumentError) { Gamba.document { _1.register_font("Inter", normal: {file: VARIABLE, variation: {wght: 400}}) } }
    assert_match "unknown option :variation (did you mean :variations?)", error.message
  end

  def test_positions_a_font_does_not_have_raise_naming_those_it_has
    error = assert_raises(Gamba::TrueType::Error) { draw(VARIABLE, variations: {wdth: 80}) }
    assert_equal "No wdth axis in Inter-Regular: its axes are wght (100 to 900)", error.message

    error = assert_raises(Gamba::TrueType::Error) { draw(VARIABLE, instance: "Heavy") }
    assert_equal 'No instance "Heavy" in Inter-Regular: its instances are Thin, ExtraLight, Light, Regular, Medium, SemiBold, Bold, ExtraBold, Black',
      error.message

    error = assert_raises(Gamba::TrueType::Error) { draw(File.join(FIXTURES, "DejaVuSans-Subset.ttf"), variations: {wght: 600}) }
    assert_equal "Not a variable font: DejaVuSans has no fvar table", error.message

    assert_raises(ArgumentError) { draw(VARIABLE, variations: {wght: "bold"}) }
    assert_raises(ArgumentError) { draw(VARIABLE, variations: [[:wght, 600]]) }
  end

  # avar 2 maps axes through a variation store of its own: read as version 1, its fonts would draw wrong shapes.
  def test_an_avar_version_2_font_is_refused
    avar = Gamba::TrueType::File.new(File.binread(VARIABLE)).table("avar").dup
    avar[0, 2] = [2].pack("n")
    error = assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(rebuilt_font(avar:), variations: {wght: 600}) }
    assert_match "avar version 2 is not supported", error.message
  end

  # Two instances drawing the same glyphs get different subset tags (ISO 32000-1 §9.6.4), however close; a name too
  # long for the 33 characters the PDF keeps ends with a hash of the whole.
  def test_instances_never_share_an_embedded_font_name
    pdf = Prawn::Document.new(compress: false) do
      [600, 650.1, 650.12].each { |weight| font(VARIABLE, variations: {wght: weight}) { text "alice" } }
    end.render
    expanded = Dir.mktmpdir do |directory|
      File.binwrite(File.join(directory, "in.pdf"), pdf)
      assert system("qpdf", "--qdf", "--object-streams=disable", File.join(directory, "in.pdf"), File.join(directory, "out.pdf"))
      File.binread(File.join(directory, "out.pdf"))
    end
    names = expanded.scan(%r{/BaseFont /(\w{6}\+[\w.-]+)}).flatten.uniq

    assert_equal ["Inter-SemiBold", "Inter_650.1wght", "Inter_650.12wght"], names.map { _1.sub(/\A\w{6}\+/, "") }
    assert_equal 3, names.map { _1[0, 6] }.uniq.size

    family = "Roboto Flex Extra Long Family Name".encode(Encoding::UTF_16BE).b
    long_named = rebuilt_font(name: [0, 1, 18, 3, 1, 0x409, 1, family.bytesize, 0].pack("n*") + family)
    long_names = [400, 700].map { Gamba::TrueType::File.new(long_named, variations: {wght: _1}).postscript_name }

    assert_equal [33, 33], long_names.map(&:size)
    assert_equal 2, long_names.uniq.size
    assert(long_names.all? { _1.match?(/\ARobotoFlexExtraLongFamil-\h{8}\z/) }, long_names.inspect)
  end

  # é (glyph 22) with its accent (glyph 94) rotated 30°, or placed by matching its point 0 to the e's point 5: the
  # bounds fontTools gives the same fonts once instanced.
  def test_rotated_and_point_matched_components_are_bounded_by_their_points
    expected = {
      rotated: {400 => [-156, -24, 1094, 1604], 600 => [-175, -23, 1126, 1637]},
      matched: {400 => [104, -24, 1094, 1132], 600 => [89, -23, 1126, 1132]}
    }
    eacute = File.binread(VARIABLE).then { Gamba::TrueType::File.new(_1).default_glyph_data(22) }
    second_flags = eacute.unpack1("@16 n")
    variants = {
      rotated: eacute.byteslice(0, 16) + [second_flags | 0x0080, 94, 356, 0, 14_189, 8_192, -8_192, 14_189].pack("n2 s>6"),
      matched: eacute.byteslice(0, 16) + [second_flags & ~0x0003, 94, 5, 0].pack("n2 C2")
    }
    variants.each do |kind, glyph|
      font = rebuilt_font(glyph_by_index: {22 => glyph})
      expected.fetch(kind).each do |weight, bounds|
        file = Gamba::TrueType::File.new(font, variations: {wght: weight})

        assert_equal bounds, file.glyph_data(22).unpack("@2 s>4"), "#{kind} at wght #{weight}"
      end
    end
  end

  # A crafted glyph of 30,000 points, half of them moved by each of 4,095 variations: interpolating the others
  # point by point once took seconds per variation. Without HVAR, advances once moved every glyph at parse time.
  def test_a_glyph_crafted_to_vary_endlessly_raises_quickly
    font = crafted_font(glyphs: [15], tuple_count: 4_095)

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    file = Gamba::TrueType::File.new(font, variations: {wght: 700})
    error = assert_raises(Gamba::TrueType::Error) { file.glyph_data(15) }
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    assert_match "its variations move more than", error.message
    assert_operator elapsed, :<, 5
    assert_equal 1522, file.advance_widths[file.glyph_by_code["H".ord]]
  end

  # Crafted glyphs that each stay under what one glyph may move once added up to minutes over a font: the budget is
  # the whole font's, so drawing stops a few glyphs in.
  def test_many_glyphs_crafted_to_vary_a_lot_raise_quickly
    glyphs = (15..24).to_a
    font = crafted_font(glyphs:, tuple_count: 33)

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    file = Gamba::TrueType::File.new(font, variations: {wght: 700})
    error = assert_raises(Gamba::TrueType::Error) { glyphs.each { file.glyph_data(_1) } }
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    assert_match "its variations move more than", error.message
    assert_operator elapsed, :<, 10
  end

  private

  # The variable fixture without HVAR, the given glyphs replaced by one of 30,000 points, half of them moved by each
  # of tuple_count variations.
  def crafted_font(glyphs:, tuple_count:)
    point_count = 30_000
    big_glyph = [1, 0, 0, point_count, point_count, point_count - 1, 0].pack("s>5 n2") +
      ([0x3F, 255].pack("C2") * (point_count / 256)) + [0x3F, (point_count % 256) - 1].pack("C2") + ("\x01".b * point_count * 2)
    deltas = [0xBF].pack("C") * ((point_count / 2 / 64) + 1)
    points = [0x80 | ((point_count / 2) >> 8), (point_count / 2) & 0xFF].pack("C2") +
      Array.new((point_count / 2 / 128.0).ceil) { |run| [[127, (point_count / 2) - 1 - (run * 128)].min].pack("C") + ([2].pack("C") * [128, (point_count / 2) - (run * 128)].min) }.join
    headers = [tuple_count | 0x8000, 4 + (tuple_count * 6)].pack("n2") + ([deltas.bytesize * 2, 0x8000, 0x4000].pack("n2 s>") * tuple_count)
    variation_data = headers + points + (deltas * 2 * tuple_count)
    glyph_count = 103
    offsets = Array.new(glyph_count + 1) { |glyph| glyphs.count { _1 < glyph } * variation_data.bytesize }
    gvar = [1, 0, 1, 0, 0, glyph_count, 1, 20 + (offsets.size * 4)].pack("n2 n2 N n2 N") + offsets.pack("N*") + (variation_data * glyphs.size)
    rebuilt_font(glyph_by_index: glyphs.to_h { [_1, big_glyph] }, gvar:, without: %w[HVAR])
  end

  # The variable fixture with glyphs replaced, a gvar table of its own, or tables left out.
  def rebuilt_font(glyph_by_index: {}, gvar: nil, name: nil, avar: nil, without: [])
    bytes = File.binread(VARIABLE)
    file = Gamba::TrueType::File.new(bytes)
    tables = Array.new(bytes.unpack1("@4 n")) { |index| bytes.unpack1("@#{12 + (index * 16)} a4") }.to_h { [_1, file.table(_1)] }
    glyphs = Array.new(file.glyph_count) { |glyph| glyph_by_index.fetch(glyph) { file.default_glyph_data(glyph) }.then { _1 + ("\x00" * (-_1.bytesize % 4)) } }
    tables["glyf"] = glyphs.join
    tables["loca"] = glyphs.each_with_object([0]) { |glyph, offsets| offsets << (offsets.last + glyph.bytesize) }.pack("N*")
    tables["head"] = tables["head"].dup.tap { _1[50, 2] = [1].pack("n") }
    tables["gvar"] = gvar if gvar
    tables["name"] = name if name
    tables["avar"] = avar if avar
    Gamba::TrueType::Subset.assemble(tables.except(*without))
  end

  def draw(path, **options)
    Prawn::Document.new(page_size: [560, 40], margin: 10) do
      font path, size: 12, **options
      text TEXT
    end.render
  end

  def font_names(pdf)
    Gamba::PdfCheck.text_layout(pdf).flat_map { |page| page.glyphs.map { _1[1] } }.uniq
  end

  def characters(pdf)
    Gamba::PdfCheck.text_layout(pdf).flat_map { |page| page.glyphs.map(&:first) }.join
  end

  def mean_difference(expected, actual, rasterizer)
    Dir.mktmpdir do |directory|
      expected_pixels, actual_pixels = {expected:, actual:}.map do |name, pdf|
        File.binwrite(File.join(directory, "#{name}.pdf"), pdf)
        image = Gamba::PdfCheck.send(rasterizer, File.join(directory, "#{name}.pdf"), File.join(directory, name.to_s)).first
        # A binary PNM: its magic number, width, height and maximum value, then the samples.
        File.binread(image).split(/\s+/, 5).last.bytes
      end
      expected_pixels.zip(actual_pixels).sum { |expected_pixel, actual_pixel| (expected_pixel - actual_pixel).abs } / expected_pixels.size.to_f
    end
  end
end
