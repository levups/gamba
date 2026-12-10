# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/pdf_objects"
require "gamba"
require "zlib"

# Fonts may come from users: each table format maps as the OpenType specification says, and a malformed font
# fails with an error, not exhausting memory or reading past its data.
class TrueTypeTest < Minitest::Test
  FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")

  def setup
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)
  end

  def test_a_format_12_cmap_cannot_map_past_unicode
    cmap = [0, 1, 3, 10, 12].pack("n3 n N") + [12, 0, 28, 0, 1].pack("n2 N3") + [0x10FFF0, 0xFFFFFFFF, 1].pack("N3")
    font = Gamba::TrueType::File.new(font_with_table("cmap", cmap))

    assert_equal [1, 16, 0], font.glyph_by_code.values_at(0x10FFF0, 0x10FFFF, 0x110000)
  end

  def test_a_format_12_cmap_cannot_declare_more_groups_than_it_holds
    cmap = [0, 1, 3, 10, 12].pack("n3 n N") + [12, 0, 28, 0, 0x7FFFFFFF].pack("n2 N3") + [65, 66, 1].pack("N3")
    font = Gamba::TrueType::File.new(font_with_table("cmap", cmap))

    assert_equal [0, 1, 2, 0], font.glyph_by_code.values_at(64, 65, 66, 67)
  end

  def test_a_format_6_cmap_maps_each_code_to_its_glyph
    cmap = [0, 1, 3, 1, 12].pack("n3 n N") + [6, 18, 0, 65, 4, 36, 37, 38, 39].pack("n9")
    font = Gamba::TrueType::File.new(font_with_table("cmap", cmap))

    assert_equal [0, 36, 37, 38, 39, 0], font.glyph_by_code.values_at(64, 65, 66, 67, 68, 69)
  end

  def test_a_format_10_cmap_maps_each_code_to_its_glyph
    cmap = [0, 1, 3, 10, 12].pack("n3 n N") + [10, 0, 28, 0, 0x10400, 4].pack("n2 N4") + [36, 37, 38, 39].pack("n4")
    font = Gamba::TrueType::File.new(font_with_table("cmap", cmap))

    assert_equal [0, 36, 37, 38, 39, 0], font.glyph_by_code.values_at(0x103FF, 0x10400, 0x10401, 0x10402, 0x10403, 0x10404)
  end

  def test_the_last_of_overlapping_cmap_groups_maps_their_shared_codes
    groups = [[60, 70, 100], [65, 66, 200], [50, 62, 300]]
    cmap = [0, 1, 3, 10, 12].pack("n3 n N") + [12, 0, 16 + (groups.size * 12), 0, groups.size].pack("n2 N3") + groups.flatten.pack("N*")
    font = Gamba::TrueType::File.new(font_with_table("cmap", cmap))

    assert_equal [0, 305, 312, 103, 200, 201, 107, 110, 0], font.glyph_by_code.values_at(49, 55, 62, 63, 65, 66, 67, 70, 71)
  end

  def test_a_format_4_segment_whose_glyphs_lie_past_the_cmap_raises
    subtable = [4, 0, 0, 4, 0, 0, 0, 70, 0xFFFF, 0, 65, 0xFFFF, 0, 1, 0x1000, 0].pack("n16")
    subtable[2, 2] = [subtable.bytesize].pack("n")

    assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(font_with_table("cmap", [0, 1, 3, 1, 12].pack("n3 n N") + subtable)) }
  end

  def test_gpos_class_kerning_reads_each_glyph_class_of_a_format_1_class_definition
    layout = Gamba::TrueType::OpenTypeLayout.new(Gamba::TrueType::File.new(font_with_table("GPOS", class_kerning_gpos)), %i[kern])

    assert_equal [-50, -80, -30], [layout.kerning(36, 57), layout.kerning(37, 57), layout.kerning(38, 57)]
  end

  def test_a_truncated_composite_glyph_raises
    font = Gamba::TrueType::File.new(File.binread(FONT))
    subset = Gamba::TrueType::Subset.new(font)
    truncated_composite = [-1, 0, 0, 0, 0].pack("s>5") + [0x0020].pack("n")

    assert_raises(Gamba::TrueType::Error) { subset.send(:remap_components, truncated_composite) }
  end

  def test_a_simple_glyph_shorter_than_its_contours_raises
    font = Gamba::TrueType::File.new(File.binread(FONT))
    subset = Gamba::TrueType::Subset.new(font)
    two_contours_one_end_point = [2, 0, 0, 0, 0].pack("s>5") + [5].pack("n")

    assert_raises(Gamba::TrueType::Error) { subset.send(:maximum_profile, [], [two_contours_one_end_point], 1) }
  end

  def test_a_kern_subtable_cannot_declare_more_pairs_than_it_holds
    records = [36, 57, -40, 36, 58, 25].pack("n2 s> n2 s>") + [57, 36].pack("n2")
    font = Gamba::TrueType::File.new(font_with_table("kern", kern_table([3, 12, 1, 6].pack("n4") + records)))

    assert_equal [-40, 25, nil], [font.kerning_offset(36, 57), font.kerning_offset(36, 58), font.kerning_offset(57, 36)]
  end

  def test_a_kern_subtable_shorter_than_its_header_raises
    assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(font_with_table("kern", kern_table([3].pack("n")))) }
  end

  # Prawn's encoding, through TTFunk: every subset holds a space, which stays in the subset of the character before it.
  def test_a_space_stays_in_the_subset_of_the_character_before_it
    font = Prawn::Document.new.font(FONT)

    assert_equal [[1, "! "], [0, "tea "], [1, "!"]], font.encode_text("€ tea €")
    assert_equal [[0, " "], [1, "! "]], font.encode_text(" € ", kerning: true)
    assert_equal [[1, "! "], [0, "tea "], [1, "!"]], Prawn::Document.new.font(FONT, features: [:liga]).encode_text("€ tea €")
  end

  # As in Prawn, each kerned run is encoded on its own: one starting with a space starts from the first subset.
  def test_a_kerned_run_starting_with_a_space_starts_from_the_first_subset
    glyph_by_code = Gamba::TrueType::File.new(File.binread(FONT)).glyph_by_code
    kern = kern_table([1, 6, 0, 0, glyph_by_code[0x20AC], glyph_by_code[32], -100].pack("n6 s>"))
    Tempfile.create(["euro_space_kerning", ".ttf"]) do |file|
      file.binmode
      file.write(font_with_table("kern", kern))
      file.close

      assert_equal [[0, "a"], [1, ["!", 48.828125]], [0, " tea"]], Prawn::Document.new.font(file.path).encode_text("a€ tea", kerning: true)
    end
  end

  # Their glyphs hash to DFEXZZ and DLCSIN: MuPDF would take these fonts for DynaLab ones and hint them.
  def test_a_subset_tag_never_starts_like_a_dynalab_font_name
    ["alice 3579Y", "alice 02357XW"].each do |text|
      document = Gamba::Prawn::Document.new
      document.font(FONT)
      document.text(text)
      font_name = PdfObjects.new(document.render).of_type("/FontDescriptor").first["/FontName"]

      assert_match %r{\A/[A-Z]{6}\+DejaVuSans\z}, font_name
      refute_match %r{\A/(?:DF|DLC)}, font_name
    end
  end

  def test_a_units_per_em_of_zero_raises
    head = Gamba::TrueType::File.new(File.binread(FONT)).table("head").dup
    head[18, 2] = [0].pack("n")

    assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(font_with_table("head", head)) }
  end

  # Each is one byte short of the fields read at fixed offsets.
  def test_tables_too_short_for_their_fields_raise
    font = Gamba::TrueType::File.new(File.binread(FONT))
    {"head" => 53, "hhea" => 35, "maxp" => 5, "OS/2" => 67, "post" => 15}.each do |tag, size|
      assert_raises(Gamba::TrueType::Error, tag) { Gamba::TrueType::File.new(font_with_table(tag, font.table(tag).byteslice(0, size))) }
    end
  end

  def test_a_font_without_a_post_table_subsets_with_a_blank_one
    font = File.binread(FONT)
    record = (0...font.unpack1("@4 n")).map { |index| 12 + (index * 16) }.find { |offset| font.byteslice(offset, 4) == "post" }
    font[record, 4] = "zzzz"
    subset = Gamba::TrueType::Subset.new(Gamba::TrueType::File.new(font))
    subset.glyph_for(36)

    post = sfnt_table(subset.bytes, "post")

    assert_equal [0x00030000, 32], [post.unpack1("N"), post.bytesize]
  end

  def test_a_subset_under_128_kib_of_glyphs_writes_a_short_loca_its_reader_follows
    font = Gamba::TrueType::File.new(File.binread(FONT))
    subset = Gamba::TrueType::Subset.new(font)
    [36, 37, 38].each { subset.glyph_for(_1) }
    bytes = subset.bytes

    assert_equal [0, 10], [sfnt_table(bytes, "head").unpack1("@50 n"), sfnt_table(bytes, "loca").bytesize]
    offsets = sfnt_table(bytes, "loca").unpack("n*").map { _1 * 2 }
    glyf = sfnt_table(bytes, "glyf")
    assert_equal glyf.bytesize, offsets.last
    assert_equal [36, 37, 38].map { font.glyph_data(_1) }, (1..3).map { glyf.byteslice(offsets[_1], font.glyph_data([36, 37, 38][_1 - 1]).bytesize) }
  end

  def test_a_woff_font_draws_the_same_document_as_its_ttf
    Dir.mktmpdir do |directory|
      woff = File.join(directory, "DejaVuSans.woff")
      File.binwrite(woff, woff_bytes(File.binread(FONT)))
      draw = ->(font) { Prawn::Document.new { font(font) && text("Hello alice Ελένη café") }.render }

      assert_equal draw.call(FONT), draw.call(woff)
    end
  end

  def test_a_woff_font_that_cannot_be_unpacked_raises
    woff = woff_bytes(File.binread(FONT))
    bomb = woff.dup.tap { _1[16, 4] = [Gamba::TrueType::Woff::MAXIMUM_SFNT_SIZE + 1].pack("N") }
    entry = woff.unpack("@#{44 + 20} a4 N N N")
    corrupt = woff.dup.tap { _1[entry[1], 4] = "\xFF\xFF\xFF\xFF".b }
    short_head = woff_bytes(font_with_table("head", Gamba::TrueType::File.new(File.binread(FONT)).table("head").byteslice(0, 20)))

    [[bomb, /more than/], [corrupt, /inflate|unpacks/], [short_head, /head table is too short/], [woff.byteslice(0, 40), /44 bytes/]].each do |bytes, message|
      error = assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(bytes) }
      assert_match message, error.message
    end
  end

  def test_a_short_post_table_subsets_padded_to_its_header
    font = Gamba::TrueType::File.new(font_with_table("post", Gamba::TrueType::File.new(File.binread(FONT)).table("post").byteslice(0, 16)))
    subset = Gamba::TrueType::Subset.new(font)
    subset.glyph_for(36)

    assert_equal 32, sfnt_table(subset.bytes, "post").bytesize
  end

  private

  # A WOFF 1.0 file of the font's tables, each compressed with zlib where that makes it smaller.
  def woff_bytes(font)
    count = font.unpack1("@4 n")
    tables = (0...count).map { |index| font.unpack("@#{12 + (index * 16)} a4 N N N").then { |tag, checksum, offset, length| [tag, checksum, font.byteslice(offset, length)] } }
    directory = +"".b
    body = +"".b
    tables.each do |tag, checksum, data|
      packed = Zlib::Deflate.deflate(data, 9)
      packed = data if packed.bytesize >= data.bytesize
      directory << [tag, 44 + (20 * count) + body.bytesize, packed.bytesize, data.bytesize, checksum].pack("a4 N4")
      body << packed << ("\0" * ((4 - (packed.bytesize % 4)) % 4))
    end
    sfnt_size = 12 + (16 * count) + tables.sum { |_tag, _checksum, data| (data.bytesize + 3) & ~3 }
    ["wOFF", font.unpack1("N"), 44 + directory.bytesize + body.bytesize, count, 0, sfnt_size, 1, 0, 0, 0, 0, 0, 0].pack("a4 N N n n N n n N5") + directory + body
  end

  # A "kern" feature for "latn" with one class pair adjustment: glyphs 36, 37 and 38 are classes 1, 2 and 3
  # before glyph 57, class 1, both in format 1 class definitions.
  def class_kerning_gpos
    pair_adjustment = [2, 32, 0x0004, 0, 42, 54, 4, 2].pack("n8") +
      [0, 0, 0, -50, 0, -80, 0, -30].pack("s>8") +
      [1, 3, 36, 37, 38].pack("n5") +
      [1, 36, 3, 1, 2, 3].pack("n6") +
      [1, 57, 1, 1].pack("n4")
    script_list = [1].pack("n") + "latn" + [8, 4, 0, 0, 0xFFFF, 1, 0].pack("n7")
    feature_list = [1].pack("n") + "kern" + [8, 0, 1, 0].pack("n4")
    lookup_list = [1, 4, 2, 0, 1, 8].pack("n6")
    [1, 0, 10, 10 + script_list.bytesize, 10 + script_list.bytesize + feature_list.bytesize].pack("n5") +
      script_list + feature_list + lookup_list + pair_adjustment
  end

  def kern_table(format0)
    [0, 1, 0, 6 + format0.bytesize, 0x0001].pack("n5") + format0
  end

  # A table of an sfnt file, read from its directory: a subset has no cmap, so TrueType::File refuses it.
  def sfnt_table(font, tag)
    record = (0...font.unpack1("@4 n")).map { |index| 12 + (index * 16) }.find { |offset| font.byteslice(offset, 4) == tag }
    offset, length = font.unpack("@#{record + 8} N2")
    font.byteslice(offset, length)
  end

  # DejaVu Sans with one table replaced: the directory is rewritten to point at the new bytes, appended last.
  def font_with_table(tag, bytes)
    font = File.binread(FONT)
    table_count = font.unpack1("@4 n")
    record = (0...table_count).map { |index| 12 + (index * 16) }.find { |offset| font.byteslice(offset, 4) == tag }
    font[record + 8, 8] = [font.bytesize, bytes.bytesize].pack("N2")
    font + bytes
  end
end
