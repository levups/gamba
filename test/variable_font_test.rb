# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"
require_relative "support/woff_bytes"

# A variable TrueType font draws as the static font of the position asked. The fixtures are subsets of Inter 4 (SIL
# Open Font License, in Inter-OFL.txt): Inter-Variable-Subset.ttf from the variable font, Inter-SemiBold-Subset.otf
# from the foundry's own SemiBold, both cut with fontTools' pyftsubset to the characters these tests draw.
class VariableFontTest < Minitest::Test
  include WoffBytes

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

  # numr, a single substitution the fixture keeps, swaps each digit for its numerator glyph: the instance moves those.
  def test_an_instance_takes_single_substitution_features
    numerator_width = ->(variations) { Prawn::Document.new.font(VARIABLE, size: 1000, features: %i[numr], **variations).compute_width_of("0") }
    instance = Gamba::TrueType::File.new(File.binread(VARIABLE), variations: {wght: 900})
    numerator = Gamba::TrueType::OpenTypeLayout.new(instance, %i[numr]).glyph_by_code["0".ord]
    pdf = Prawn::Document.new { font(VARIABLE, variations: {wght: 900}, features: %i[numr]) { text "1,024" } }.render

    refute_equal instance.glyph_by_code["0".ord], numerator
    assert_equal Integer(instance.advance_widths[numerator] * 1000.0 / instance.header.units_per_em), numerator_width.call(variations: {wght: 900})
    refute_equal numerator_width.call({}), numerator_width.call(variations: {wght: 900})
    assert_equal ["1,024", ["Inter-Black"]], [characters(pdf), font_names(pdf)]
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

    error = assert_raises(Gamba::TrueType::Error) { draw("Helvetica-Bold", variations: {wght: 700}) }
    assert_equal "Not a variable font: Helvetica-Bold is an AFM font", error.message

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
    names = expanded(pdf).scan(%r{/BaseFont /(\w{6}\+[\w.-]+)}).flatten.uniq

    assert_equal ["Inter-SemiBold", "Inter_650.1wght", "Inter_650.12wght"], names.map { _1.sub(/\A\w{6}\+/, "") }
    assert_equal 3, names.map { _1[0, 6] }.uniq.size

    family = "Roboto Flex Extra Long Family Name".encode(Encoding::UTF_16BE).b
    long_named = rebuilt_font(name: [0, 1, 18, 3, 1, 0x409, 1, family.bytesize, 0].pack("n*") + family)
    long_names = [400, 700].map { Gamba::TrueType::File.new(long_named, variations: {wght: _1}).postscript_name }

    assert_equal [33, 33], long_names.map(&:size)
    assert_equal 2, long_names.uniq.size
    assert(long_names.all? { _1.match?(/\ARobotoFlexExtraLongFamil-\h{8}\z/) }, long_names.inspect)
  end

  # head holds the default's extremes, which a heavier instance's glyphs reach past: the FontBBox of an instance is
  # that of the glyphs it embeds.
  def test_an_instances_font_bbox_encloses_its_glyphs
    default = Gamba::TrueType::File.new(File.binread(VARIABLE))
    extremes = Array.new(default.glyph_count) { default.default_glyph_data(_1) }.select { _1.bytesize >= 10 }.map { _1.unpack("@2 s>4") }.transpose
    font = Tempfile.create(["variable", ".ttf"], binmode: true) do |tempfile|
      tempfile.write(rebuilt_font(head_extremes: [extremes[0].min, extremes[1].min, extremes[2].max, extremes[3].max]))
      tempfile.close
      expanded(draw(tempfile.path, variations: {wght: 900}))
    end
    font_bbox = font[%r{/FontBBox\s*\[([^\]]*)\]}, 1].split.map(&:to_i)

    instance = Gamba::TrueType::File.new(File.binread(VARIABLE), variations: {wght: 900})
    scale = 1000.0 / instance.header.units_per_em
    x_min, y_min, x_max, y_max = TEXT.each_char.map { instance.glyph_data(instance.glyph_by_code[_1.ord]) }.select { _1.bytesize >= 10 }.map { _1.unpack("@2 s>4") }.transpose
    assert_operator font_bbox[0], :<=, (x_min.min * scale).floor
    assert_operator font_bbox[1], :<=, (y_min.min * scale).floor
    assert_operator font_bbox[2], :>=, (x_max.max * scale).floor
    assert_operator font_bbox[3], :>=, (y_max.max * scale).floor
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

  # A crafted glyph of 3,000 points, half of them moved by each of 4,095 variations: interpolating the others point
  # by point once took a second per variation at 30,000 points. Without HVAR, advances once moved every glyph at
  # parse time.
  def test_a_glyph_crafted_to_vary_endlessly_raises_quickly
    font = crafted_font(glyphs: [15], tuple_count: 4_095, point_count: 3_000)

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    file = Gamba::TrueType::File.new(font, variations: {wght: 700})
    assert_equal 1522, file.advance_widths[file.glyph_by_code["H".ord]]
    error = assert_raises(Gamba::TrueType::Error) { file.glyph_data(15) }
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    assert_match "its glyphs read and move more than", error.message
    assert_operator elapsed, :<, 10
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

    assert_match "its glyphs read and move more than", error.message
    assert_operator elapsed, :<, 20
  end

  # The instance is cached for the life of the process, and the budget sized from the font: one whose glyphs store a
  # delta for each point they move, as real glyphs do, draws all of them, 4 million points in all here.
  def test_a_font_whose_deltas_are_stored_draws_all_its_glyphs
    glyphs = (1..102).to_a
    file = Gamba::TrueType::File.new(crafted_font(glyphs:, tuple_count: 20, point_count: 2_000, zero_deltas: false), variations: {wght: 700})

    assert(glyphs.all? { file.glyph_data(_1).bytesize > 10 })
  end

  # Each composite keeps its component's points, moved: 71 of one 30,000-point glyph would hold 2 million, and a
  # thousand of them gigabytes, without a single variation.
  def test_composites_crafted_to_hold_many_points_raise
    composite = [-1, 0, 0, 0, 0].pack("s>5") + [0x0002, 15, 0, 0].pack("n2 c2")
    glyphs = {15 => big_glyph(30_000)}.merge((30..100).to_h { [_1, composite] })
    file = Gamba::TrueType::File.new(rebuilt_font(glyph_by_index: glyphs, gvar: gvar_table({}), without: %w[HVAR]), variations: {wght: 700})

    error = assert_raises(Gamba::TrueType::Error) { (30..100).each { file.glyph_data(_1) } }
    assert_match "its glyphs read and move more than", error.message
  end

  # A chain of 14 composites around a glyph of 65,000 points, all at the origin, moves its points again at each level:
  # each of the 87 composites drawn around the chain counts them 15 times, not once, and the budget runs out two in.
  def test_composites_nested_in_a_chain_count_their_points_at_each_level
    point = [1, 0, 0, 0, 0, 64_999, 0].pack("s>5 n2") + ([0x39, 255].pack("C2") * 253) + [0x39, 231].pack("C2")
    chain = (2..15).to_h { [_1, [-1, 0, 0, 0, 0].pack("s>5") + [0x0002, _1 - 1, 0, 0].pack("n2 c2")] }
    wrapper = [-1, 0, 0, 0, 0].pack("s>5") + [0x0002, 15, 0, 0].pack("n2 c2")
    glyphs = {1 => point}.merge(chain, (16..102).to_h { [_1, wrapper] })
    file = Gamba::TrueType::File.new(rebuilt_font(glyph_by_index: glyphs, gvar: gvar_table({}), without: %w[HVAR]), variations: {wght: 700})

    drawn = (16..102).take_while do |glyph|
      file.glyph_data(glyph)
    rescue Gamba::TrueType::Error => error
      assert_match "its glyphs read and move more than", error.message
      false
    end
    assert_operator drawn.size, :<, 5
  end

  # Variations that do not apply at a position are read all the same: 87 glyphs of 4,095 each, after one glyph that
  # moves 6 million points, take the font past its budget of 6.6 million. Past the ceiling, 60 MB of them would
  # otherwise take another 10 seconds.
  def test_variations_that_do_not_apply_count
    unused = [4_095, 4 + (4_095 * 6)].pack("n2") + ([0, 0x8000, -16_384].pack("n2 s>") * 4_095)
    gvar = gvar_table({15 => crafted_variation_data(200)}.merge((16..102).to_h { [_1, unused] }))
    file = Gamba::TrueType::File.new(rebuilt_font(glyph_by_index: {15 => big_glyph(30_000)}, gvar:, without: %w[HVAR]), variations: {wght: 900})

    error = assert_raises(Gamba::TrueType::Error) { (15..102).each { file.glyph_data(_1) } }
    assert_match "its glyphs read and move more than", error.message
  end

  # fvar instance records of 0 bytes would all read the same bytes, as many times as the header asks.
  def test_fvar_records_that_overlap_raise
    fvar = Gamba::TrueType::File.new(File.binread(VARIABLE)).table("fvar").dup
    fvar[14, 2] = [0].pack("n")
    error = assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(rebuilt_font(fvar:), variations: {wght: 600}) }
    assert_equal "Malformed font: its fvar instances are 0 bytes, for 1 axes", error.message
  end

  # Each region index and delta HVAR reads counts: item data offsets two bytes apart overlap, and each glyph's
  # advance would otherwise read 32,767 regions anew.
  def test_an_hvar_table_crafted_to_read_its_regions_for_every_glyph_raises
    error = assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(rebuilt_font(hvar: crafted_hvar), variations: {wght: 900}) }
    assert_match "its HVAR table has more than", error.message
  end

  # fontTools' _setCoordinates: the side bearing is the bounds' left edge less the moved left phantom point, which
  # .notdef, empty, puts 328 units to the left of the origin.
  def test_side_bearings_are_measured_from_the_left_phantom_point
    default = Gamba::TrueType::File.new(File.binread(VARIABLE))
    instance = Gamba::TrueType::File.new(File.binread(VARIABLE), variations: {wght: 400})

    assert_equal 328, instance.left_side_bearing(0)
    assert_equal Array.new(default.glyph_count) { default.default_left_side_bearing(_1).then { |raw| (raw >= 0x8000) ? raw - 0x10000 : raw } },
      Array.new(default.glyph_count) { instance.left_side_bearing(_1) }
  end

  # Two points 32,000 units apart, moved 600 units further each: their 33,200 apart do not fit glyf's 16-bit step.
  def test_points_moved_too_far_apart_raise
    glyph = [1, -16_000, 0, 16_000, 0].pack("s>5") + [1, 0].pack("n2") + [0x21, 0x21].pack("C2") + [-16_000, 32_000].pack("s>2")
    tuple = "\x00".b + [0x45, -600, 600, 0, 0, 0, 0].pack("C s>6") + [0x85].pack("C")
    variation = [1, 10, tuple.bytesize, 0xA000, 0x4000].pack("n2 n2 s>") + tuple
    font = rebuilt_font(glyph_by_index: {15 => glyph}, gvar: gvar_table({15 => variation}), without: %w[HVAR])

    assert_equal [-16_000, 16_000], Gamba::TrueType::File.new(font, variations: {wght: 400}).glyph_data(15).unpack("@2 s> x2 s>")
    error = assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(font, variations: {wght: 900}).glyph_data(15) }
    assert_match "more than 32,767 units apart", error.message
  end

  # Names are read once each: 10,000 named instances took a pass over the name table's 10,000 records each.
  def test_a_font_naming_many_instances_opens_quickly
    count = 10_000
    fvar = [1, 0, 16, 2, 1, 20, count, 8].pack("n8") + ["wght", 100 << 16, 400 << 16, 900 << 16, 0, 256].pack("a4 l>3 n2") +
      Array.new(count) { [256 + _1, 0, 400 << 16].pack("n2 l>") }.join
    names = Array.new(count) { [3, 1, 0x409, 256 + _1, 8, 0] }
    font = rebuilt_font(fvar:, name: name_table(names, "Thin".encode(Encoding::UTF_16BE).b), without: %w[avar])

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_equal "unnamed_600wght", Gamba::TrueType::File.new(font, variations: {wght: 600}).postscript_name
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 3
  end

  # A Windows record in Arabic (0x0401) sorts before US English (0x0409): instances are found and named in English.
  # Shared point numbers are read once and walked by each variation: 32,767 of them, under 300 variations, for a glyph
  # of 16 points, would walk 10 million points uncounted.
  def test_shared_point_numbers_count_for_each_variation
    tuple_count = 300
    points = [0xFF, 0xFF].pack("C2") + (([0x7F].pack("C") + ("\x00".b * 128)) * 256)
    deltas = [0xBF].pack("C") * 512 * 2
    headers = [tuple_count | 0x8000, 4 + (tuple_count * 6)].pack("n2") + ([deltas.bytesize, 0x8000, 0x4000].pack("n2 s>") * tuple_count)
    glyph = Gamba::TrueType::File.new(File.binread(VARIABLE)).glyph_by_code["H".ord]
    file = Gamba::TrueType::File.new(rebuilt_font(gvar: gvar_table({glyph => headers + points + (deltas * tuple_count)})), variations: {wght: 900})

    error = assert_raises(Gamba::TrueType::Error) { file.glyph_data(glyph) }
    assert_match "its glyphs read and move more than", error.message
  end

  # Glyphs of 65,000 points, all at the origin, take a few hundred bytes each: a small font of them raises before
  # it moves millions of points.
  def test_a_small_font_of_huge_glyphs_raises
    glyphs = (1..40).to_a
    huge = [1, 0, 0, 0, 0].pack("s>5") + [64_999, 0].pack("n2") + ([0x39, 255].pack("C2") * 253) + [0x39, 231].pack("C2")
    file = Gamba::TrueType::File.new(rebuilt_font(glyph_by_index: glyphs.to_h { [_1, huge] }, gvar: gvar_table({})), variations: {wght: 700})

    error = assert_raises(Gamba::TrueType::Error) { glyphs.each { file.glyph_data(_1) } }
    assert_match "its glyphs read and move more than", error.message
  end

  # A composite that nests too deep fails alone: the composites it holds, each within the depth allowed, still draw.
  def test_a_composite_nesting_too_deep_leaves_those_it_holds_drawable
    o = Gamba::TrueType::File.new(File.binread(VARIABLE)).glyph_by_code["o".ord]
    chain = (80..96).to_h { |glyph| [glyph, [-1, 0, 0, 0, 0].pack("s>5") + [0x0002, (glyph == 80) ? o : glyph - 1, 0, 0].pack("n2 c2")] }
    file = Gamba::TrueType::File.new(rebuilt_font(glyph_by_index: chain), variations: {wght: 700})

    error = assert_raises(Gamba::TrueType::Error) { file.glyph_data(96) }
    assert_equal "Malformed font: its composite glyphs nest more than 16 deep", error.message
    assert_operator file.glyph_data(95).bytesize, :>, 10
    assert_operator file.glyph_data(80).bytesize, :>, 10

    drawn_first = Gamba::TrueType::File.new(rebuilt_font(glyph_by_index: chain), variations: {wght: 700})
    assert_operator drawn_first.glyph_data(95).bytesize, :>, 10
    assert_raises(Gamba::TrueType::Error) { drawn_first.glyph_data(96) }
  end

  # A composite that holds itself, then 8,000 components more, fails too deep once: the 82 composites around it fail
  # at once, rather than read its components 16 times each, uncounted.
  def test_a_composite_too_deep_fails_at_once_from_each_composite_holding_it
    component = ->(glyph, more) { [more ? 0x0022 : 0x0002, glyph, 0, 0].pack("n2 c2") }
    looping = [-1, 0, 0, 0, 0].pack("s>5") + component.call(20, true) + (component.call(0, true) * 7_999) + component.call(0, false)
    wrapper = [-1, 0, 0, 0, 0].pack("s>5") + component.call(20, false)
    file = Gamba::TrueType::File.new(rebuilt_font(glyph_by_index: {20 => looping}.merge((21..102).to_h { [_1, wrapper] }), gvar: gvar_table({})), variations: {wght: 700})

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    (21..102).each do |glyph|
      error = assert_raises(Gamba::TrueType::Error) { file.glyph_data(glyph) }
      assert_equal "Malformed font: its composite glyphs nest more than 16 deep", error.message
    end
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
  end

  # variations: false, as `bold && {wght: 700}` gives, is the default position, as nil is.
  def test_variations_false_is_the_default_position
    assert_equal draw(VARIABLE), draw(VARIABLE, variations: false)
  end

  # instance: false likewise, beside a position or a named instance.
  def test_false_beside_an_instance_or_a_position_is_left_out
    assert_equal draw(VARIABLE, instance: "SemiBold"), draw(VARIABLE, instance: "SemiBold", variations: false)
    assert_equal draw(VARIABLE, variations: {wght: 700}), draw(VARIABLE, variations: {wght: 700}, instance: false)
    assert_equal Gamba::TrueType::File.open(VARIABLE, instance: "SemiBold").postscript_name,
      Gamba::TrueType::File.open(VARIABLE, variations: false, instance: "SemiBold").postscript_name
  end

  # One document asking for a position with and without instance: false embeds the font once.
  def test_false_beside_a_position_is_the_same_font
    document = Prawn::Document.new

    assert_same document.find_font(VARIABLE, variations: {wght: 700}), document.find_font(VARIABLE, variations: {wght: 700}, instance: false)
  end

  # The points of a glyph that fails count once: drawing it again and again leaves the font's other glyphs drawable.
  def test_a_glyph_that_fails_fails_alone
    file = Gamba::TrueType::File.new(rebuilt_font(glyph_by_index: {15 => big_glyph(30_000).byteslice(0..-1_000)}, gvar: gvar_table({})), variations: {wght: 700})

    messages = Array.new(100) { assert_raises(Gamba::TrueType::Error) { file.glyph_data(15) }.message }
    assert_equal ["Malformed font: glyph 15: simple glyph truncated in its coordinates"], messages.uniq
    assert_operator file.glyph_data(file.glyph_by_code["o".ord]).bytesize, :>, 10
  end

  # The budget grows with glyf as with gvar: a font that varies none of its 102 glyphs of 21,000 points draws them all.
  def test_a_font_varying_few_of_its_glyphs_draws_them_all
    glyphs = (1..102).to_a
    file = Gamba::TrueType::File.new(rebuilt_font(glyph_by_index: glyphs.to_h { [_1, big_glyph(21_000)] }, gvar: gvar_table({})), variations: {wght: 700})

    assert(glyphs.all? { file.glyph_data(_1).bytesize > 10 })
  end

  # Axis tags are four printable ASCII characters (OpenType's Tag): any other raises as a malformed font or a wrong
  # argument, never as an encoding error once joined to a font's UTF-8 name.
  def test_axis_tags_that_are_not_ascii_raise
    fvar = Gamba::TrueType::File.new(File.binread(VARIABLE)).table("fvar").dup
    fvar[fvar.unpack1("@4 n"), 4] = "\xFFght".b
    name = "Ïnter".encode(Encoding::UTF_16BE).b
    font = rebuilt_font(fvar:, name: name_table([[3, 1, 0x409, 6, name.bytesize, 0]], name))

    error = assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(font, variations: {wght: 650}) }
    assert_equal 'Malformed font: its fvar axis tag "\xFFght" is not four ASCII characters', error.message
    assert_raises(ArgumentError) { Gamba::TrueType::File.new(File.binread(VARIABLE), variations: {"\xFFght".b => 650}) }
  end

  # 6 MB of zeros past gvar's last glyph shrink to a few kilobytes in a WOFF: the budget follows the bytes given,
  # which would otherwise let a 60 KB file hold a request for a minute.
  def test_a_compressed_font_is_budgeted_by_the_bytes_given
    woff = woff_bytes(crafted_font(glyphs: [15], tuple_count: 4_095, point_count: 3_000, gvar_padding: 6_000_000))

    error = assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(woff, variations: {wght: 700}).glyph_data(15) }
    assert_operator error.message[/more than (\d+) points/, 1].to_i, :<, 3_000_000
  end

  # 24 MB of zeros past gvar's last glyph, uncompressed, would budget 50 million points: past 40 million, the most
  # a font of any size may move, a glyph whose 1,500 variations move 45 million raises.
  def test_a_large_font_is_budgeted_no_more_than_the_ceiling
    file = Gamba::TrueType::File.new(crafted_font(glyphs: [15], tuple_count: 1_500, gvar_padding: 24_000_000), variations: {wght: 700})

    error = assert_raises(Gamba::TrueType::Error) { file.glyph_data(15) }
    assert_equal "Malformed font: glyph 15: its glyphs read and move more than 40000000 points in all", error.message
  end

  # Shared tuples run past gvar's end by a byte: read once, when the font opens, not again for each glyph drawn.
  def test_a_gvar_whose_shared_tuples_run_past_its_end_raises_on_open
    tuples_offset = 20 + (104 * 4)
    gvar = [1, 0, 1, 65_535, tuples_offset, 103, 1, tuples_offset + 131_069].pack("n4 N n2 N") + ([0].pack("N") * 104) + ("\x00".b * 131_069)

    error = assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(rebuilt_font(gvar:), variations: {wght: 700}) }
    assert_equal "Malformed font: its gvar shared tuples run past the table", error.message
  end

  def test_a_position_is_cached_however_it_is_written
    assert_same Gamba::TrueType::File.open(VARIABLE, variations: {wght: 700}), Gamba::TrueType::File.open(VARIABLE, variations: {"wght" => 700.0})
  end

  # An axis written twice, as a symbol and as a string, would leave the last value given and share its cache key
  # with the hash written the other way round, whose last value is the other one.
  def test_an_axis_given_twice_raises
    error = assert_raises(ArgumentError) { Gamba::TrueType::File.open(VARIABLE, variations: {:wght => 700, "wght" => 500}) }
    assert_equal "variations: takes each axis once, not wght twice", error.message
  end

  # The cache keeps its own copy of the name: changed by its caller once opened, it would leave a key no lookup
  # finds, and that eviction would look for forever.
  def test_an_instance_name_changed_after_opening_leaves_the_cache_whole
    name = +"ExtraBold"
    opened = Gamba::TrueType::File.open(VARIABLE, instance: name)
    name.replace("Thin")

    assert_same opened, Gamba::TrueType::File.open(VARIABLE, instance: "ExtraBold")
  end

  def test_instances_are_named_in_english
    original = Gamba::TrueType::File.new(File.binread(VARIABLE)).table("name")
    count, strings_offset = original.unpack("@2 n2")
    records = Array.new(count) { original.unpack("@#{6 + (_1 * 12)} n6") }
    strings = original.byteslice(strings_offset..)
    arabic = "عادي".encode(Encoding::UTF_16BE).b
    localized = records.select { _1[0] == 3 }.map { |platform, encoding, _, id, _, _| [platform, encoding, 0x401, id, arabic.bytesize, strings.bytesize] }
    font = rebuilt_font(name: name_table((localized + records).sort_by { _1.first(4) }, strings + arabic))

    assert_equal %w[Inter-SemiBold Inter_650wght], [{instance: "SemiBold"}, {variations: {wght: 650}}].map { Gamba::TrueType::File.new(font, **_1).postscript_name }
  end

  def test_an_instance_is_bold_or_italic_as_its_position_is
    document = Prawn::Document.new
    fonts = [{}, {variations: {wght: 400}}, {variations: {wght: 700}}, {instance: "Black"}].map { document.font(VARIABLE, **_1) }

    assert_equal [false, false, true, true], fonts.map(&:bold?)
    assert_equal [false, false, false, false], fonts.map(&:italic?)
  end

  def test_a_family_takes_variations_per_face
    error = assert_raises(ArgumentError) do
      Prawn::Document.new do
        font_families.update("Inter" => {normal: VARIABLE})
        font "Inter", variations: {wght: 650}
      end
    end
    assert_match "a family takes them per face", error.message
  end

  private

  # A gvar table for the variable fixture's 103 glyphs, varying those given.
  def gvar_table(variation_by_glyph)
    glyph_count = 103
    offsets = Array.new(glyph_count + 1) { |glyph| variation_by_glyph.sum { |varied, data| (varied < glyph) ? data.bytesize : 0 } }
    [1, 0, 1, 0, 0, glyph_count, 1, 20 + (offsets.size * 4)].pack("n2 n2 N n2 N") + offsets.pack("N*") + variation_by_glyph.sort.map(&:last).join
  end

  def name_table(records, strings)
    [0, records.size, 6 + (records.size * 12)].pack("n3") + records.map { _1.pack("n6") }.join + strings
  end

  # An HVAR whose 103 item data offsets lie two bytes apart in a run of 0x7FFF words, each read as data of 32,767
  # items over 32,767 regions, of a list of 32,768; glyph n maps to item 0 of data n.
  def crafted_hvar
    region_count = 32_768
    regions = [1, region_count].pack("n2") + ([0, 0x4000, 0x4000].pack("s>3") * region_count)
    store_header_size = 8 + (103 * 4)
    store = [1, store_header_size, 103].pack("n N n") + Array.new(103) { store_header_size + regions.bytesize + (_1 * 2) }.pack("N*") +
      regions + ([0x7FFF].pack("n") * 70_000)
    mapping = [0, 0x17, 103].pack("C2 n") + Array.new(103) { _1 << 8 }.pack("n*")
    [1, 0, 20 + mapping.bytesize, 20, 0, 0].pack("n2 N4") + mapping + store
  end

  # The variable fixture without HVAR, the given glyphs replaced by one of point_count points, half of them moved by
  # each of tuple_count variations.
  def crafted_font(glyphs:, tuple_count:, point_count: 30_000, zero_deltas: true, gvar_padding: 0)
    big_glyph = big_glyph(point_count)
    variation_data = crafted_variation_data(tuple_count, point_count:, zero_deltas:)
    gvar = gvar_table(glyphs.to_h { [_1, variation_data] }) + ("\x00".b * gvar_padding)
    rebuilt_font(glyph_by_index: glyphs.to_h { [_1, big_glyph] }, gvar:, without: %w[HVAR])
  end

  # A glyph's variations at the wght peak, each moving half of its point_count points.
  def crafted_variation_data(tuple_count, point_count: 30_000, zero_deltas: true)
    deltas = (zero_deltas ? [0xBF].pack("C") : ([0x3F] + ([1] * 64)).pack("C*")) * ((point_count / 2 / 64) + 1)
    points = [0x80 | ((point_count / 2) >> 8), (point_count / 2) & 0xFF].pack("C2") +
      Array.new((point_count / 2 / 128.0).ceil) { |run| [[127, (point_count / 2) - 1 - (run * 128)].min].pack("C") + ([2].pack("C") * [128, (point_count / 2) - (run * 128)].min) }.join
    headers = [tuple_count | 0x8000, 4 + (tuple_count * 6)].pack("n2") + ([deltas.bytesize * 2, 0x8000, 0x4000].pack("n2 s>") * tuple_count)
    headers + points + (deltas * 2 * tuple_count)
  end

  # One contour of point_count points a unit apart, in a few hundred bytes: repeated flags, one byte per coordinate.
  def big_glyph(point_count)
    [1, 0, 0, point_count, point_count, point_count - 1, 0].pack("s>5 n2") +
      ([0x3F, 255].pack("C2") * (point_count / 256)) + [0x3F, (point_count % 256) - 1].pack("C2") + ("\x01".b * point_count * 2)
  end

  # The variable fixture with glyphs replaced, tables of its own, or tables left out.
  def rebuilt_font(glyph_by_index: {}, gvar: nil, name: nil, avar: nil, fvar: nil, hvar: nil, head_extremes: nil, without: [])
    bytes = File.binread(VARIABLE)
    file = Gamba::TrueType::File.new(bytes)
    tables = Array.new(bytes.unpack1("@4 n")) { |index| bytes.unpack1("@#{12 + (index * 16)} a4") }.to_h { [_1, file.table(_1)] }
    glyphs = Array.new(file.glyph_count) { |glyph| glyph_by_index.fetch(glyph) { file.default_glyph_data(glyph) }.then { _1 + ("\x00" * (-_1.bytesize % 4)) } }
    tables["glyf"] = glyphs.join
    tables["loca"] = glyphs.each_with_object([0]) { |glyph, offsets| offsets << (offsets.last + glyph.bytesize) }.pack("N*")
    tables["head"] = tables["head"].dup.tap { _1[50, 2] = [1].pack("n") }
    tables["head"][36, 8] = head_extremes.pack("s>4") if head_extremes
    tables["gvar"] = gvar if gvar
    tables["name"] = name if name
    tables["avar"] = avar if avar
    tables["fvar"] = fvar if fvar
    tables["HVAR"] = hvar if hvar
    Gamba::TrueType::Subset.assemble(tables.except(*without))
  end

  def draw(path, **options)
    Prawn::Document.new(page_size: [560, 40], margin: 10) do
      font path, size: 12, **options
      text TEXT
    end.render
  end

  # The PDF without object streams, its objects readable.
  def expanded(pdf)
    Dir.mktmpdir do |directory|
      File.binwrite(File.join(directory, "in.pdf"), pdf)
      assert system("qpdf", "--qdf", "--object-streams=disable", File.join(directory, "in.pdf"), File.join(directory, "out.pdf"))
      File.binread(File.join(directory, "out.pdf"))
    end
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
