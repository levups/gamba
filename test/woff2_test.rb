# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/corrupt_inputs"
require "gamba/prawn"
begin
  require "brotli"
rescue LoadError
  # TruffleRuby cannot build the brotli gem: the Gemfile leaves it out there.
end
require "timeout"

# WOFF 2 fonts unpack into the TrueType or OpenType font they hold. The fixtures are a subset of DejaVu Sans (its
# license, in its name table, allows it): DejaVuSans-Subset.woff2 from Google's woff2_compress 1.0.2, which transforms
# glyf and loca; DejaVuSans-Subset-hmtx.woff2 from fontTools 4.69.1 (`fonttools ttLib.woff2 compress
# --hmtx-transform`), which also transforms hmtx; DejaVuSans-Subset.ttf is what Google's woff2_decompress unpacks both to.
class Woff2Test < Minitest::Test
  FIXTURES = File.join(__dir__, "fixtures/fonts")
  TTF = File.join(FIXTURES, "DejaVuSans-Subset.ttf")
  WOFF2_FONTS = %w[DejaVuSans-Subset.woff2 DejaVuSans-Subset-hmtx.woff2].map { File.join(FIXTURES, _1) }.freeze
  CORPUS_FONTS = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts")
  TEXT = "Hello alice Ελένη café"
  SECONDS_PER_CASE = 10

  def setup
    skip "the brotli gem is not installed" unless defined?(Brotli) || name == "test_a_woff2_font_without_the_brotli_gem_raises_saying_so"
  end

  def test_a_woff2_font_unpacks_to_the_tables_the_reference_decoder_gives
    expected = sfnt_tables(File.binread(TTF))
    WOFF2_FONTS.each do |path|
      actual = sfnt_tables(Gamba::TrueType::Woff2.decode(File.binread(path).b))

      assert_equal expected.keys.sort, actual.keys.sort
      # checkSumAdjustment covers the whole file, whose tables woff2_decompress lays out in another order.
      [expected, actual].each { |tables| tables["head"] = tables["head"].dup.tap { _1[8, 4] = "\x00" * 4 } }
      expected.each { |tag, data| assert_equal data, actual[tag], "#{File.basename(path)}: #{tag}" }
    end
  end

  def test_a_woff2_font_draws_the_same_document_as_its_ttf
    WOFF2_FONTS.each { |path| assert_equal draw(TTF), draw(path) }
  end

  # The fixtures' glyphs went through the glyf transform: they draw as the font they were subset from.
  def test_a_woff2_font_draws_the_glyphs_of_the_font_it_was_made_from
    original = File.join(CORPUS_FONTS, "DejaVuSans.ttf")
    skip CORPUS_MISSING_MESSAGE unless File.exist?(original)

    WOFF2_FONTS.each do |path|
      differences = Gamba::PdfCheck.page_differences(draw(original), draw(path))

      assert_empty differences, "#{File.basename(path)}:\n#{differences.join("\n")}"
    end
  end

  def test_untransformed_woff2_fonts_draw_the_same_document_as_their_ttf_and_otf
    fonts = %w[DejaVuSans.ttf Bodoni-Book.otf].map { File.join(CORPUS_FONTS, _1) }
    skip CORPUS_MISSING_MESSAGE unless fonts.all? { File.exist?(_1) }

    fonts.each do |font|
      Dir.mktmpdir do |directory|
        woff2 = File.join(directory, "#{File.basename(font, ".*")}.woff2")
        File.binwrite(woff2, untransformed_woff2(File.binread(font)))

        assert_equal draw(font), draw(woff2)
      end
    end
  end

  def test_a_woff2_font_without_the_brotli_gem_raises_saying_so
    woff2 = Gamba::TrueType::Woff2.new(File.binread(WOFF2_FONTS.first).b)
    woff2.define_singleton_method(:require) { |name| raise LoadError, "cannot load such file -- #{name}" }

    error = assert_raises(Gamba::TrueType::Error) { woff2.sfnt }
    assert_match(/need the brotli gem/, error.message)
  end

  def test_a_woff2_collection_raises_saying_it_is_not_supported
    collection = File.binread(WOFF2_FONTS.first).b.tap { _1[4, 4] = "ttcf" }

    error = assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(collection) }
    assert_match(/collections are not supported/, error.message)
  end

  def test_malformed_woff2_fonts_raise
    woff2 = File.binread(WOFF2_FONTS.first).b
    flavor = woff2.unpack1("@4 N")
    entries = woff2_entries(woff2)
    glyf = entries.index { _1.first == "glyf" }
    loca = entries.index { _1.first == "loca" }
    head = entries.find { _1.first == "head" }
    with_entry = ->(index, stream) { woff2_container(flavor, entries.dup.tap { _1[index] = _1[index].dup.tap { |entry| entry[3] = stream } }) }
    cases = {
      woff2.byteslice(0, 40) => /48 bytes/,
      woff2 + "\x00".b => /length/,
      woff2_container(flavor, [head], compressed: Brotli.deflate("\x00" * 10_000_000)) => /unpacks past its 54 bytes/,
      woff2_container(flavor, [head], compressed: Brotli.deflate("\x00" * 50)) => /unpacks to 50 bytes, not 54/,
      woff2_container(flavor, [head], compressed: Brotli.deflate(head[3]).byteslice(0..-3)) => /does not unpack|ends early/,
      woff2_container(flavor, [head, ["zzzz", 0, 0x4000001, ""]]) => /more than/,
      woff2_container(flavor, [head, ["zzzz", 0, 100_000, ""]]) => /over 100 times the file/,
      header(flavor, 1, 3) + "\x01\x80\x01".b => /starts with a zero/,
      header(flavor, 1, 6) + "\x01\xFF\xFF\xFF\xFF\x7F".b => /exceeds 32 bits/,
      woff2_container(flavor, entries.reject { _1.first == "head" }) => /no head table/,
      with_entry.call(glyf, entries[glyf][3].byteslice(0, 2000)) => /glyf.* ends early/,
      with_entry.call(glyf, entries[glyf][3].dup.tap { _1[4, 2] = [1000].pack("n") }) => /glyf and maxp count different glyphs/,
      with_entry.call(loca, "\x00\x00".b) => /loca table is not empty/
    }
    cases.each do |bytes, message|
      error = assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(bytes) }
      assert_match message, error.message
    end
  end

  def test_an_overlap_bitmap_marks_the_first_point_of_its_glyphs
    woff2 = File.binread(WOFF2_FONTS.first).b
    entries = woff2_entries(woff2)
    glyf = entries.find { _1.first == "glyf" }
    glyph_count = glyf[3].unpack1("@4 n")
    glyf[3] = glyf[3].dup.tap { _1[2, 2] = [1].pack("n") } + "\x80".b + ("\x00".b * (((glyph_count + 7) / 8) - 1))

    font = Gamba::TrueType::File.new(woff2_container(woff2.unpack1("@4 N"), entries))
    reference = Gamba::TrueType::File.new(File.binread(TTF))
    notdef = font.glyph_data(0)
    contour_count = notdef.unpack1("s>")
    first_flag = 10 + (2 * contour_count) + 2 + notdef.unpack1("@#{10 + (2 * contour_count)} n")

    assert_equal reference.glyph_data(0).getbyte(first_flag) | 0x40, notdef.getbyte(first_flag)
    assert_equal (1...glyph_count).map { reference.glyph_data(_1) }, (1...glyph_count).map { font.glyph_data(_1) }
  end

  def test_a_transformed_hmtx_reads_the_side_bearings_it_holds
    woff2 = File.binread(WOFF2_FONTS.last).b
    entries = woff2_entries(woff2)
    hmtx = entries.find { _1.first == "hmtx" }
    metrics = sfnt_tables(File.binread(TTF))["hmtx"].unpack("n*").each_slice(2).to_a
    side_bearings = metrics.map { |_advance, side_bearing| (side_bearing + 1) & 0xFFFF }

    hmtx[3] = [2].pack("C") + metrics.map(&:first).pack("n*") + side_bearings.pack("n*")
    font = Gamba::TrueType::Woff2.decode(woff2_container(woff2.unpack1("@4 N"), entries))
    assert_equal metrics.map(&:first).zip(side_bearings).flatten.pack("n*"), sfnt_tables(font)["hmtx"]

    hmtx[3] = hmtx[3].dup.tap { _1[0] = "\x00" }
    error = assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::Woff2.decode(woff2_container(woff2.unpack1("@4 N"), entries)) }
    assert_match(/hmtx flags/, error.message)
  end

  # The transformed streams, corrupted after Brotli, reach the glyf and hmtx reconstruction.
  def test_corrupted_woff2_transforms_unpack_or_raise_an_error
    corrupter = CorruptInputs.new(20261201)
    picker = Random.new(20261201)
    failures = []
    WOFF2_FONTS.each do |path|
      woff2 = File.binread(path).b
      entries = woff2_entries(woff2)
      transformed = entries.each_index.select { |index| [["glyf", 0], ["hmtx", 1]].include?(entries[index].first(2)) }
      200.times do |index|
        corrupted = entries.map(&:dup)
        target = transformed.sample(random: picker)
        corrupted[target][3] = corrupter.corrupt(corrupted[target][3])
        bytes = woff2_container(woff2.unpack1("@4 N"), corrupted)
        Timeout.timeout(SECONDS_PER_CASE) { Gamba::TrueType::File.new(bytes) }
      rescue Gamba::TrueType::Error
        nil
      rescue StandardError, NoMemoryError, SystemStackError => exception
        failures << "#{File.basename(path)} case #{index}: #{exception.class}: #{exception.message}"
      end
    end

    assert_empty failures
  end

  private

  def draw(font_path)
    Prawn::Document.new { font(font_path) && text(TEXT) }.render
  end

  def sfnt_tables(font)
    (0...font.unpack1("@4 n")).to_h do |index|
      tag, _checksum, offset, length = font.unpack("@#{12 + (index * 16)} a4 N3")
      [tag, font.byteslice(offset, length)]
    end
  end

  # A WOFF 2 file holding every table of the font as it is, glyf and loca included.
  def untransformed_woff2(font)
    entries = sfnt_tables(font).map { |tag, data| [tag, %w[glyf loca].include?(tag) ? 3 : 0, data.bytesize, data] }
    woff2_container(font.unpack1("N"), entries)
  end

  # [tag, transform version, original length, stream] for each table of a WOFF 2 file, in directory order.
  def woff2_entries(woff2)
    directory = Gamba::TrueType::Woff2::Stream.new(woff2.byteslice(48..), "table directory")
    reader = Gamba::TrueType::Woff2.new(woff2)
    entries = Array.new(woff2.unpack1("@12 n")) { reader.send(:read_entry, directory) }
    data = Gamba::TrueType::Woff2::Stream.new(Brotli.inflate(woff2.byteslice(48 + directory.position, woff2.unpack1("@20 N"))), "font data")
    entries.map do |entry|
      version = entry.transform_version || (%w[glyf loca].include?(entry.tag) ? 3 : 0)
      [entry.tag, version, entry.original_length, data.bytes(entry.stream_length)]
    end
  end

  # A WOFF 2 file of these entries: a transformed table gives its stream's length as its transform length.
  def woff2_container(flavor, entries, compressed: nil)
    directory = entries.map do |tag, version, original_length, stream|
      known = Gamba::TrueType::Woff2::KNOWN_TAGS.index(tag)
      transformed = version != (%w[glyf loca].include?(tag) ? 3 : 0)
      [(version << 6) | (known || 63)].pack("C") + (known ? "" : tag) + base128(original_length) + (transformed ? base128(stream.bytesize) : "")
    end.join.b
    compressed ||= Brotli.deflate(entries.map(&:last).join.b, quality: 1)
    header(flavor, entries.size, directory.bytesize + compressed.bytesize, compressed.bytesize) + directory + compressed
  end

  def header(flavor, table_count, body_size, compressed_size = 0)
    ["wOF2", flavor, 48 + body_size, table_count, 0, 0, compressed_size, 1, 0, 0, 0, 0, 0, 0].pack("a4 N N n n N N n n N5")
  end

  def base128(value)
    groups = [value & 0x7F]
    groups.unshift(0x80 | (value & 0x7F)) while (value >>= 7).positive?
    groups.pack("C*")
  end
end
