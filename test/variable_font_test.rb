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

  private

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
