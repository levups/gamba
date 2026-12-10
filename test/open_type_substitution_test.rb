# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"
require "objspace"
require "timeout"

# Features that swap one glyph for another (GSUB lookup type 1): tabular figures, small capitals. The fixtures are
# subsets of Inter (SIL Open Font License 1.1, test/fixtures/fonts/Inter-OFL.txt), with CFF and TrueType outlines.
class OpenTypeSubstitutionTest < Minitest::Test
  FONTS = %w[otf ttf].to_h { |extension| [extension, File.expand_path("fixtures/fonts/Inter-Subset.#{extension}", __dir__)] }
  FakeFont = Struct.new(:gsub, :glyph_by_code, :glyph_count) do
    def table(tag)
      gsub if tag == "GSUB"
    end
  end

  def test_tabular_figures_give_every_digit_the_same_width
    FONTS.each do |extension, font|
      proportional = Prawn::Document.new.font(font)
      tabular = Prawn::Document.new.font(font, features: %i[tnum])

      refute_equal proportional.compute_width_of("1111"), proportional.compute_width_of("0000"), extension
      assert_equal tabular.compute_width_of("1111"), tabular.compute_width_of("0000"), extension
    end
  end

  def test_substituted_glyphs_extract_as_the_characters_typed
    FONTS.each do |extension, font|
      pdf = Prawn::Document.new {
        font font, features: %i[tnum smcp kern]
        text "Small Caps 1,024.50"
      }.render

      assert_equal "Small Caps 1,024.50", extracted_text(pdf), extension
    end
  end

  # A CFF font's character identifiers are its glyph indices: when a feature sends two characters to one glyph
  # (c2sc turns M into the small capital smcp makes of m), ToUnicode names the first one drawn. TrueType fonts
  # give a code to each character.
  def test_characters_sharing_a_substituted_glyph_extract_as_the_first_one_in_cff_fonts
    texts = FONTS.transform_values do |font|
      extracted_text(Prawn::Document.new {
        font font, features: %i[c2sc]
        text "Mail mail"
      }.render)
    end

    assert_equal({"otf" => "Mail Mail", "ttf" => "Mail mail"}, texts)
  end

  def test_a_registered_font_takes_single_substitution_features
    width = ->(features) { Gamba.document { |document| document.register_font("Inter", normal: FONTS["ttf"], features:) }.text_width("1111", font: "Inter") }

    assert_operator width.call(%i[liga kern tnum]), :>, width.call(%i[liga kern])
  end

  def test_small_capitals_draw_other_glyphs_than_the_letters
    FONTS.each do |extension, font|
      file = Gamba::TrueType::File.open(font)
      layout = Gamba::TrueType::OpenTypeLayout.new(file, %i[smcp])

      refute_equal file.glyph_by_code["a".ord], layout.glyph_by_code["a".ord], extension
      assert_equal file.glyph_by_code["A".ord], layout.glyph_by_code["A".ord], extension
    end
  end

  def test_lookups_apply_in_the_order_of_the_font
    layout = Gamba::TrueType::OpenTypeLayout.new(Gamba::TrueType::File.open(FONTS["otf"]), %i[smcp c2sc])

    assert_equal layout.glyph_by_code["a".ord], layout.glyph_by_code["A".ord]
  end

  def test_fonts_without_single_substitution_features_keep_their_glyphs
    file = Gamba::TrueType::File.open(FONTS["ttf"])

    assert_same file.glyph_by_code, Gamba::TrueType::OpenTypeLayout.new(file, %i[liga kern]).glyph_by_code
    assert_same file.glyph_by_code, Gamba::TrueType::OpenTypeLayout.new(file, %i[onum]).glyph_by_code
    assert_equal Prawn::Document.new.font(FONTS["ttf"]).compute_width_of("Small Caps 1111"),
      Prawn::Document.new.font(FONTS["ttf"], features: %i[kern]).compute_width_of("Small Caps 1111", kerning: false)
  end

  def test_both_subtable_formats_and_extension_lookups
    lookups = [
      [1, [single_format1(delta: 10, glyphs: [1, 2])]],
      [7, [extension(1, single_format2(glyphs: [3], substitutes: [30]))]],
      [1, [single_format2(glyphs: [11, 30], substitutes: [21, 31])]]
    ]
    layout = layout_for(gsub({"smcp" => [0, 2], "onum" => [1]}, lookups), %i[smcp onum])

    assert_equal [21, 12, 31, 4, 0], [65, 66, 67, 68, 69].map { layout.glyph_by_code[_1] }
  end

  # A few bytes of format 12 cmap map every code point: each document using the font holds only the codes it draws.
  def test_a_cmap_of_every_code_point_is_not_copied
    glyph_by_code = (0..0x10FFFF).to_h { [_1, 1] }
    glyph_by_code.default = 0
    font = FakeFont.new(gsub({"smcp" => [0]}, [[1, [single_format1(delta: 10, glyphs: [1])]]]), glyph_by_code.freeze, 40)
    layout = Gamba::TrueType::OpenTypeLayout.new(font, %i[smcp])

    assert_equal 11, layout.glyph_by_code[65]
    assert_operator layout.glyph_by_code.size, :<, 100
  end

  def test_lookups_without_subtables_change_nothing
    empty_extension = [7, []]
    single = [1, [single_format1(delta: 10, glyphs: [1])]]

    [[empty_extension, single], [single, empty_extension]].each do |lookups|
      layout = layout_for(gsub({"smcp" => [0, 1]}, lookups), %i[smcp])

      assert_equal 11, layout.glyph_by_code[65]
    end
  end

  # f (1) and l (2) join into glyph 9. A lookup before liga that swaps l keeps them apart, one after it does not,
  # and swaps the ligature itself when it covers it.
  def test_ligatures_take_their_place_in_the_order_of_the_lookups
    swap_l = [1, [single_format1(delta: 1, glyphs: [2])]]
    swap_ligature = [1, [single_format1(delta: 1, glyphs: [9])]]
    ligatures = [4, [ligature_f_l]]
    features = %i[liga salt]

    assert_equal [[1, 65], [3, 66]], layout_for(gsub({"salt" => [0], "liga" => [1]}, [swap_l, ligatures]), features).shape([65, 66])
    assert_equal [[9, [65, 66]]], layout_for(gsub({"liga" => [0], "salt" => [1]}, [ligatures, swap_l]), features).shape([65, 66])
    assert_equal [[10, [65, 66]], [3, 66]], layout_for(gsub({"liga" => [0], "salt" => [1, 2]}, [ligatures, swap_l, swap_ligature]), features).shape([65, 66, 66])
  end

  def test_a_feature_doing_more_than_swapping_glyphs_is_left_out
    lookups = [[1, [single_format1(delta: 10, glyphs: [1])]], [4, [[1].pack("n")]]]
    layout = layout_for(gsub({"frac" => [0, 1]}, lookups), %i[frac])

    assert_equal 1, layout.glyph_by_code[65]
  end

  def test_substitutes_outside_the_font_become_notdef
    layout = layout_for(gsub({"smcp" => [0]}, [[1, [single_format1(delta: 1000, glyphs: [1])]]]), %i[smcp])

    assert_equal 0, layout.glyph_by_code[65]
  end

  def test_ligatures_outside_the_font_become_notdef
    ligature = [1, 18, 1, 8, 1, 4, 1000, 2, 2].pack("n*") + coverage([1])
    layout = layout_for(gsub({"liga" => [0]}, [[4, [ligature]]]), %i[liga])

    assert_equal [[0, [65, 66]]], layout.shape([65, 66])
  end

  def test_tables_reading_one_large_coverage_over_and_over_raise_at_once
    whole_font = [2, 1, 0, 0xFFFF, 0].pack("n*")
    single = Array.new(40) { [1, 6, 1].pack("n3") + whole_font }
    ligature = Array.new(40) { [1, 6, 0].pack("n3") + whole_font }
    repeated_lookup = Array.new(10, 0)

    [[gsub({"smcp" => repeated_lookup}, [[1, single]]), %i[smcp]], [gsub({"liga" => repeated_lookup}, [[4, ligature]]), %i[liga]]].each do |table, features|
      assert_raises(Gamba::TrueType::Error) { Timeout.timeout(5) { layout_for(table, features) } }
    end
  end

  # Twenty extension lookups whose subtables, past the lookup list, each cover 60,000 glyphs: more than a small
  # table may name, as large fonts' tables do.
  def test_large_tables_may_name_as_many_glyphs_as_their_size_holds
    count = 20
    subtable = single_format1(delta: 1, glyphs: (1..60_000).to_a)
    lookups = Array.new(count) { |index| [7, [[1, 1, (16 * count) + (index * subtable.bytesize) - (16 * index) - 8].pack("n2 N")]] }
    layout = Gamba::TrueType::OpenTypeLayout.new(FakeFont.new(gsub({"smcp" => [*0...count]}, lookups) + (subtable * count), {65 => 1}, 40), %i[smcp])

    assert_equal 21, layout.glyph_by_code[65]
  end

  # 3,000 lookups overlapping in a run of [1, 0, 9000] words, each listing 9,000 subtables of empty coverage.
  def test_overlapping_lookups_listing_many_subtables_raise_at_once
    count = 3000
    table = gsub({"smcp" => [*0...count]}, []).byteslice(0...-2)
    table += [count, *Array.new(count) { |index| 2 + (2 * count) + (6 * index) }].pack("n*") + ([1, 0, 9000] * (count + 3100)).pack("n*")

    assert_raises(Gamba::TrueType::Error) { Timeout.timeout(5) { layout_for(table, %i[smcp]) } }
  end

  # 130 subtables over one whole-font coverage, padded with 4 MB the budget grows with: the ceiling still holds.
  def test_padded_tables_reading_one_large_coverage_over_and_over_raise
    whole_font = [2, 1, 0, 0xFFFF, 0].pack("n*")
    table = gsub({"smcp" => [0]}, [[1, Array.new(130) { [1, 6, 1].pack("n3") + whole_font }]]) + ("\0" * 4_000_000)

    assert_raises(Gamba::TrueType::Error) { Timeout.timeout(5) { layout_for(table, %i[smcp]) } }
  end

  # 3,600 extension lookups sharing one subtable of 65,535 substitutes that covers a single glyph.
  def test_lookups_sharing_one_long_substitute_list_raise_at_once
    count = 3600
    shared = single_format2(glyphs: [1], substitutes: Array.new(0xFFFF, 5))
    lookups = Array.new(count) { |index| [7, [[1, 1, (16 * (count - index)) - 8].pack("n2 N")]] }
    table = gsub({"smcp" => [*0...count]}, lookups) + shared

    assert_raises(Gamba::TrueType::Error) { Timeout.timeout(5) { layout_for(table, %i[smcp]) } }
  end

  # 20 extension lookups sharing one subtable whose coverage lists 65,535 empty ranges: a range reads as slowly as
  # three glyphs, so 1.3 million ranges spend more than the 2.6 million glyphs this table's size allows.
  def test_lookups_sharing_one_coverage_of_empty_ranges_raise
    count = 20
    shared = [1, 6, 1, 2, 0xFFFF, *([1, 0, 0] * 0xFFFF)].pack("n*")
    lookups = Array.new(count) { |index| [7, [[1, 1, (16 * (count - index)) - 8].pack("n2 N")]] }
    table = gsub({"smcp" => [*0...count]}, lookups) + shared

    assert_raises(Gamba::TrueType::Error) { layout_for(table, %i[smcp]) }
  end

  # 20 extension lookups sharing one subtable whose coverage lists 21,845 ranges of three glyphs: a range costs its
  # glyphs plus three, so 2.6 million spend more than the 1.6 million glyphs this table's size allows.
  def test_lookups_sharing_one_coverage_of_three_glyph_ranges_raise
    count = 20
    ranges = 0xFFFF / 3
    shared = [1, 6, 1, 2, ranges, *Array.new(ranges) { |range| [range * 3, (range * 3) + 2, range * 3] }.flatten].pack("n*")
    lookups = Array.new(count) { |index| [7, [[1, 1, (16 * (count - index)) - 8].pack("n2 N")]] }
    table = gsub({"smcp" => [*0...count]}, lookups) + shared

    assert_raises(Gamba::TrueType::Error) { layout_for(table, %i[smcp]) }
  end

  # 10 pair subtables sharing one class definition of 65,535 one-glyph ranges, read twice each.
  def test_pair_subtables_sharing_one_class_definition_of_short_ranges_raise
    count = 10
    shared = [2, 0xFFFF, *Array.new(0xFFFF) { |glyph| [glyph, glyph, 1] }.flatten].pack("n*")
    subtables = Array.new(count) { |index| [2, 18, 4, 0, 24 * (count - index), 24 * (count - index), 1, 1, 0, 1, 1, 1].pack("n*") }

    assert_raises(Gamba::TrueType::Error) { kern_layout(gsub({"kern" => [0]}, [[2, subtables]]) + shared) }
  end

  # Seven pair subtables reading one class definition of every glyph as both their class definitions.
  def test_pair_subtables_sharing_one_class_definition_hold_it_once
    count = 7
    class_definition = [2, 1, 0, 0xFFFF, 1].pack("n*")
    subtables = Array.new(count) { |index| [2, (18 * (count - index)) + class_definition.bytesize, 4, 0, 18 * (count - index), 18 * (count - index), 1, 1, 0].pack("n*") }
    table = gsub({"kern" => [0]}, [[2, subtables]]) + class_definition + [1, 1, 5].pack("n*")
    GC.disable
    before = GC.stat[:malloc_increase_bytes]
    kern_layout(table)

    assert_operator GC.stat[:malloc_increase_bytes] - before, :<, 8 << 20
  ensure
    GC.enable
  end

  # 400 pair subtables of ten bytes, each declaring 65,535 pair sets past the end of its table.
  def test_pair_subtables_declaring_more_pair_sets_than_their_table_holds_raise_at_once
    count = 400
    subtables = Array.new(count) { |index| [1, 10 * (count - index), 4, 0, 0xFFFF].pack("n*") }
    subtables[-1] += [1, 1, 5].pack("n*")

    assert_raises(Gamba::TrueType::Error) { Timeout.timeout(5) { kern_layout(gsub({"kern" => [0]}, [[2, subtables]])) } }
  end

  # 1,000 first glyphs sharing one pair set of 5,000 records, the last of them naming glyph 7.
  def test_pairs_of_one_long_pair_set_are_looked_up_at_once
    covered = 1000
    records = 5000
    set = [records, *([0xFFFF, 0] * (records - 1)), 7, -40 & 0xFFFF].pack("n*")
    subtable = [1, 10 + (2 * covered), 4, 0, covered, *Array.new(covered, 20 + (2 * covered))].pack("n*") + [2, 1, 0, covered - 1, 0].pack("n*") + set
    layout = kern_layout(gsub({"kern" => [0]}, [[2, [subtable]]]))

    Timeout.timeout(5) { (0...covered).each { |left| (1..24).each { |right| layout.kerning(left, right) } } }
    assert_equal [-40, nil], [layout.kerning(3, 7), layout.kerning(3, 25)]
  end

  # A pair set declaring three records where the table holds one.
  def test_a_pair_set_past_the_end_of_its_table_raises
    subtable = [1, 12, 4, 0, 1, 18].pack("n*") + coverage([5]) + [3, 7, -40 & 0xFFFF].pack("n*")
    layout = kern_layout(gsub({"kern" => [0]}, [[2, [subtable]]]))

    assert_raises(Gamba::TrueType::Error) { layout.kerning(5, 9) }
  end

  # Ten subtables each covering the whole font, in a table padded to afford them: a layout, kept by its document,
  # keeps none of them.
  def test_coverages_read_while_building_a_layout_are_not_kept
    count = 10
    subtables = Array.new(count) { [1, 6, 1].pack("n3") + [2, 1, 0, 0xFFFF, 0].pack("n*") }
    table = gsub({"smcp" => [0]}, [[1, subtables]]) + ("\0".b * (1 << 20))
    GC.start
    before = ObjectSpace.memsize_of_all
    layout = layout_for(table, %i[smcp])
    GC.start

    assert_operator ObjectSpace.memsize_of_all - before, :<, 8 << 20
    assert_equal 2, layout.glyph_by_code[65]
  end

  def test_ligature_sets_naming_one_long_ligature_over_and_over_raise_at_once
    offsets = Array.new(200, 2 + (2 * 200))
    long_ligature = [1, 8, 1, 14].pack("n*") + coverage([1]) + [200, *offsets].pack("n*") + [9, 0xFFFF, *Array.new(0xFFFE, 2)].pack("n*")

    assert_raises(Gamba::TrueType::Error) { Timeout.timeout(5) { layout_for(gsub({"liga" => [0]}, [[4, [long_ligature]]]), %i[liga]) } }
  end

  # 15 ligature sets naming one set of 30,000 ligatures, each the same one-component ligature: a ligature costs its
  # components plus three, so 1.8 million spend more than the 1.3 million glyphs this table's size allows.
  def test_ligature_sets_naming_many_short_ligatures_over_and_over_raise
    sets = 15
    ligatures = 30_000
    set = 6 + (2 * sets) + 4 + (2 * sets)
    header = [1, 6 + (2 * sets), sets, *Array.new(sets, set)].pack("n*")
    subtable = header + coverage([*1..sets]) + [ligatures, *Array.new(ligatures, 2 + (2 * ligatures)), 9, 1].pack("n*")

    assert_raises(Gamba::TrueType::Error) { layout_for(gsub({"liga" => [0]}, [[4, [subtable]]]), %i[liga]) }
  end

  def test_malformed_tables_raise
    valid = gsub({"smcp" => [0]}, [[1, [single_format2(glyphs: [1, 2], substitutes: [3, 4])]]])
    truncated = valid.byteslice(0, valid.bytesize - 3)
    short_substitutes = gsub({"smcp" => [0]}, [[1, [single_format2(glyphs: [1, 2], substitutes: [3])]]])
    missing_lookup = gsub({"smcp" => [5]}, [[1, [single_format1(delta: 1, glyphs: [1])]]])
    overlapping_ranges = gsub({"smcp" => [0]}, [[1, [[1, 6, 1].pack("n3") + [2, 4000, *[0, 0xFFFF, 0] * 4000].pack("n*")]]])

    [truncated, short_substitutes, missing_lookup, overlapping_ranges].each do |table|
      assert_raises(Gamba::TrueType::Error) { Timeout.timeout(5) { layout_for(table, %i[smcp]) } }
    end
  end

  private

  def layout_for(table, features)
    glyph_by_code = {65 => 1, 66 => 2, 67 => 3, 68 => 4}
    glyph_by_code.default = 0
    Gamba::TrueType::OpenTypeLayout.new(FakeFont.new(table, glyph_by_code.freeze, 40), features)
  end

  def kern_layout(table)
    font = FakeFont.new(table, {65 => 1}, 40)
    def font.table(tag) = (gsub if tag == "GPOS")
    Gamba::TrueType::OpenTypeLayout.new(font, %i[kern])
  end

  # A GSUB table with a latn script whose default language uses every feature, {tag => [lookup index, …]}, and
  # lookups [[type, [subtable bytes, …]], …].
  def gsub(features, lookups)
    script_list = [1, "latn", 8, 4, 0, 0, 0xFFFF, features.size, *0...features.size].pack("n a4 n*")
    feature_tables = features.values.map { |indices| [0, indices.size, *indices].pack("n*") }
    feature_list = [features.size].pack("n") + features.keys.each_with_index.map { |tag, index|
      [tag, 2 + (6 * features.size) + feature_tables.first(index).sum(&:bytesize)].pack("a4 n")
    }.join + feature_tables.join
    lookup_tables = lookups.map do |type, subtables|
      header_size = 6 + (2 * subtables.size)
      offsets = subtables.each_index.map { |index| header_size + subtables.first(index).sum(&:bytesize) }
      [type, 0, subtables.size, *offsets].pack("n*") + subtables.join
    end
    lookup_list = [lookups.size, *lookup_tables.each_index.map { |index| 2 + (2 * lookups.size) + lookup_tables.first(index).sum(&:bytesize) }].pack("n*") + lookup_tables.join
    [0x10000, 10, 10 + script_list.bytesize, 10 + script_list.bytesize + feature_list.bytesize].pack("N n3") + script_list + feature_list + lookup_list
  end

  def single_format1(delta:, glyphs:)
    [1, 6, delta].pack("n3") + coverage(glyphs)
  end

  def single_format2(glyphs:, substitutes:)
    [2, 6 + (2 * substitutes.size), substitutes.size, *substitutes].pack("n*") + coverage(glyphs)
  end

  # One ligature set for glyph 1, holding one ligature: glyph 9 for 1 followed by 2.
  def ligature_f_l
    [1, 18, 1, 8, 1, 4, 9, 2, 2].pack("n*") + coverage([1])
  end

  def extension(type, subtable)
    [1, type, 8].pack("n2 N") + subtable
  end

  def coverage(glyphs)
    [1, glyphs.size, *glyphs].pack("n*")
  end

  def extracted_text(pdf)
    Gamba::PdfCheck.with_path(pdf) do |path|
      Oracle.mutool("draw", "-F", "txt", "-o", "-", path).force_encoding(Encoding::UTF_8).strip
    end
  end
end
