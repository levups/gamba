# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"
require "objspace"
require "timeout"
require "zlib"

# Documents built from what users send (fonts, images, markup, PDFs to combine, metadata) must render or fail
# with an error Gamba names, quickly: never hang, never write an invalid PDF, never leak what they encrypt.
class HostileInputTest < Minitest::Test
  FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")
  CFF_FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/Bodoni-Book.otf")
  SECONDS = 10

  def test_a_composite_glyph_containing_itself_ends_the_component_walk
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    file = Gamba::TrueType::File.new(File.binread(FONT))
    composites = {5 => 5, 6 => 7, 7 => 6}.transform_values { [-1, 0, 0, 0, 0].pack("s>5") + [0x0002, _1, 0, 0].pack("n2c2") }
    file.define_singleton_method(:glyph_data) { |glyph| composites.fetch(glyph, "".b) }
    subset = Gamba::TrueType::Subset.new(file)
    [5, 6].each { subset.glyph_for(_1) }

    Timeout.timeout(SECONDS) { subset.add_components([5, 6]) }
    assert_equal [0, 5, 6, 7], subset.original_glyphs
  end

  def test_overlapping_format_4_segments_are_refused
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    segments = 80
    subtable = [4, 0, 0, segments * 2, 0, 0, 0].pack("n7") + ([0xFFFF] * segments).pack("n*") + "\0\0".b +
      ([0] * segments).pack("n*") + ([1] * segments).pack("n*") + ([0] * segments).pack("n*")
    subtable[2, 2] = [subtable.bytesize].pack("n")
    error = assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(font_with_table("cmap", [0, 1, 3, 1, 12].pack("n4N") + subtable)) }
    assert_match(/cmap maps/, error.message)
  end

  def test_overlapping_format_12_groups_are_refused
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    cmap = [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 0, 0, 8].pack("n2N3") + ([0, 0x10FFFF, 1].pack("N3") * 8)
    assert_raises(Gamba::TrueType::Error) { Gamba::TrueType::File.new(font_with_table("cmap", cmap)) }
  end

  # Parsed fonts stay cached: an SVG's @font-face may load dozens of these, each kept for the life of the process.
  def test_a_format_12_group_mapping_every_code_point_holds_only_the_codes_looked_up
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    cmap = [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 28, 0, 1].pack("n2N3") + [0, 0x10FFFF, 0].pack("N3")
    GC.disable
    before = GC.stat[:malloc_increase_bytes]
    font = Gamba::TrueType::File.new(font_with_table("cmap", cmap))

    assert_operator GC.stat[:malloc_increase_bytes] - before, :<, 4 << 20
    assert_equal [0, 65, 0], font.glyph_by_code.values_at(0, 65, 0x10FFFF)
  ensure
    GC.enable
  end

  # Groups that do not overlap, listed from the last code down, cost what they cost listed in order.
  def test_format_12_groups_listed_backwards_cost_what_they_cost_in_order
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    groups = Array.new(100_000) { |index| [index * 2, index * 2, 1] }
    allocated = [groups, groups.reverse].map do |listed|
      input = font_with_table("cmap", [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 16 + (listed.size * 12), 0, listed.size].pack("n2N3") + listed.flatten.pack("N*"))
      before = GC.stat(:total_allocated_objects)
      font = Gamba::TrueType::File.new(input)
      assert_equal [1, 0, 1], font.glyph_by_code.values_at(0, 1, 2)
      GC.stat(:total_allocated_objects) - before
    end

    assert_operator allocated.last, :<, allocated.first * 1.5
  end

  # 100,000 one-code groups and 200,000 that end before they start: a parsed font keeps a few words per group mapped.
  def test_a_format_12_cmap_of_many_groups_keeps_little_past_its_bytes
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    groups = Array.new(100_000) { |index| [index * 2, index * 2, 1] } + Array.new(200_000) { [10, 9, 1] }
    cmap = [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 16 + (groups.size * 12), 0, groups.size].pack("n2N3") + groups.flatten.pack("N*")
    input = font_with_table("cmap", cmap)
    font, retained = retained_after { Gamba::TrueType::File.new(input) }

    assert_operator retained, :<, 4 << 20
    assert_equal [1, 0, 1], font.glyph_by_code.values_at(0, 1, 2)
  end

  # A format 4 cmap followed by 4 MB of other subtables, then by another table.
  def test_a_format_4_cmap_keeps_none_of_its_table_past_the_font_bytes
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    subtable = [4, 0, 0, 4, 0, 0, 0, 66, 0xFFFF, 0, 65, 0xFFFF, 0, 1, 4, 0, 36, 37].pack("n18")
    subtable[2, 2] = [subtable.bytesize].pack("n")
    cmap = [0, 1, 3, 1, 12].pack("n3 n N") + subtable + ("\0".b * (4 << 20))
    input = font_with_table("cmap", cmap) + ("\0".b * 16)
    font, retained = retained_after { Gamba::TrueType::File.new(input) }

    assert_operator retained, :<, 2 << 20
    assert_equal [36, 37], font.glyph_by_code.values_at(65, 66)
  end

  # Codes missing from the font, as a fallback check asks of each character, leave room for those it maps.
  def test_codes_missing_from_a_font_do_not_crowd_out_those_it_maps
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    glyph_by_code = Gamba::TrueType::File.new(File.binread(FONT)).glyph_by_code
    glyph_by_code["A".ord]
    (0xF0000...0xF8000).each { glyph_by_code[_1] }

    assert glyph_by_code.key?("A".ord)
  end

  def test_a_name_table_with_records_past_its_end_leaves_the_font_usable
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    [[0, 0xFFFF, 6].pack("n3"), [0, 1, 18, 3, 1, 0x409, 6].pack("n7")].each do |name|
      Tempfile.create(["name", ".ttf"]) do |file|
        file.binmode
        file.write(font_with_table("name", name))
        file.close
        assert pdf_valid?(Prawn::Document.new {
          font file.path
          text "alice"
        }.render)
      end
    end
  end

  def test_fonts_are_embedded_by_their_outlines_whatever_their_extension
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT) && File.exist?(CFF_FONT)

    {FONT => ".otf", CFF_FONT => ".ttf"}.each do |source, extension|
      Tempfile.create(["outlines", extension]) do |file|
        file.binmode
        file.write(File.binread(source))
        file.close
        assert pdf_valid?(Prawn::Document.new {
          font file.path
          text "alice"
        }.render), "#{File.basename(source)} as #{extension}"
      end
    end
  end

  def test_the_parsed_font_cache_keeps_a_bounded_number_of_files
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Dir.mktmpdir do |directory|
      (Gamba::TrueType::File::MAXIMUM_CACHED_FILES + 5).times do |index|
        path = File.join(directory, "alice-#{index}.ttf")
        FileUtils.cp(FONT, path)
        Gamba::TrueType::File.open(path)
      end
    end
    assert_operator Gamba::TrueType::File::FILES_BY_KEY.size, :<=, Gamba::TrueType::File::MAXIMUM_CACHED_FILES
  end

  # A slow font, a crafted WOFF 2 among them, is parsed outside the cache's lock: other fonts open meanwhile.
  def test_a_font_being_parsed_holds_back_no_other
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    parsing = Queue.new
    release = Queue.new
    Gamba::TrueType::File.open(FONT)
    Dir.mktmpdir do |directory|
      slow = File.join(directory, "slow.ttf")
      FileUtils.cp(FONT, slow)
      held_parses do
        if Thread.current[:hold_parse]
          parsing << true
          release.pop
        end
      end
      thread = Thread.new do
        Thread.current[:hold_parse] = true
        Gamba::TrueType::File.open(slow)
      end
      parsing.pop

      assert Timeout.timeout(SECONDS) { Gamba::TrueType::File.open(FONT) }
    ensure
      release.push(true)
      thread&.join
      unhold_parses
    end
  end

  def test_threads_opening_one_font_at_once_parse_it_once
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    parses = Queue.new
    release = Queue.new
    Dir.mktmpdir do |directory|
      path = File.join(directory, "shared.ttf")
      FileUtils.cp(FONT, path)
      held_parses do
        parses << true
        release.pop
      end
      first = Thread.new { Gamba::TrueType::File.open(path) }
      Timeout.timeout(SECONDS) { Thread.pass until parses.size == 1 }
      # A waiter killed meanwhile, as a request timing out would be, leaves the next one waiting on the same parse.
      killed = Thread.new { Gamba::TrueType::File.open(path) }
      Timeout.timeout(SECONDS) { Thread.pass until killed.status == "sleep" }
      killed.kill.join
      second = Thread.new { Gamba::TrueType::File.open(path) }
      Timeout.timeout(SECONDS) { Thread.pass until second.status == "sleep" }
      release.push(true)

      assert_same(*Timeout.timeout(SECONDS) { [first.value, second.value] })
      assert_equal 1, parses.size
    ensure
      3.times { release.push(true) }
      [first, killed, second].compact.each { |thread| thread.join(SECONDS) }
      unhold_parses
    end
  end

  # A collection's font count sized the array of names: a TTF named .ttc, or a count past the file, raise instead.
  def test_a_collection_counts_no_more_fonts_than_it_holds
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    Dir.mktmpdir do |directory|
      not_a_collection = File.join(directory, "alice.ttc")
      FileUtils.cp(FONT, not_a_collection)
      lying = File.join(directory, "lying.ttc")
      File.binwrite(lying, ["ttcf", 0x00010000, 0xFFFFFFFF, 16].pack("a4 N3") + File.binread(FONT))

      [not_a_collection, lying].each do |path|
        assert_raises(Gamba::TrueType::Error) { Timeout.timeout(SECONDS) { Gamba::Prawn::Fonts::TTC.font_names(path) } }
      end
    end
  end

  def test_truncated_or_empty_jpegs_raise_a_format_error
    sof = "\xFF\xD8\xFF\xC0\x00\x11\x08".b
    ["\xFF\xD8\xFF\xE0".b, "\xFF\xD8\xFF\xC0\x00\x11\x08\x00".b, sof + [0, 10, 3].pack("nnC"), sof + [10, 0, 3].pack("nnC"),
      "\xFF\xD8\xFF\xC0\x00\x11\x00".b + [10, 10, 3].pack("nnC")].each do |jpeg|
      assert_raises(Prawn::Images::JPG::FormatError, jpeg.inspect) { Prawn::Document.new { image StringIO.new(jpeg) }.render }
    end
  end

  def test_a_png_without_a_complete_row_still_writes_its_image_as_a_stream
    [0, 6].each do |color_type|
      png = png(Zlib::Deflate.deflate(""), color_type:)
      assert pdf_valid?(Prawn::Document.new { image StringIO.new(png) }.render), "color type #{color_type}"
    end
  end

  def test_a_short_transparency_chunk_is_ignored
    png = png(Zlib::Deflate.deflate("\x00\x01\x02\x03".b), color_type: 2, extra: chunk("tRNS", "\x00\x01"))
    refute_includes uncompressed(Prawn::Document.new { image StringIO.new(png) }.render), "/Mask"
  end

  def test_an_indexed_png_needs_a_palette_of_1_to_256_colors
    [+"", "\x00" * 771].each do |palette|
      png = png(Zlib::Deflate.deflate("\x00\x00".b), color_type: 3, extra: chunk("PLTE", palette))
      assert_raises(Prawn::Errors::UnsupportedImageType) { Prawn::Document.new { image StringIO.new(png) }.render }
    end
  end

  def test_packed_palette_indices_take_the_opacity_of_their_color
    # Two rows of 10 pixels at 2 bits, colors 0, 1, 2, 3 in turn; color 1 is transparent and color 2 half opaque.
    rows = ["\x00\x1B\x1B\x10".b, "\x00\xE4\xE4\xE0".b]
    png = png(Zlib::Deflate.deflate(rows.join), width: 10, height: 2, color_type: 3, bits: 2,
      extra: chunk("PLTE", "\x00" * 12) + chunk("tRNS", "\xFF\x00\x80".b))
    image = Prawn::Images::PNG.new(png).build_pdf_object(Prawn::Document.new)
    opacity = [0xFF, 0x00, 0x80, 0xFF]
    expected = [[0, 1, 2, 3, 0, 1, 2, 3, 0, 1], [3, 2, 1, 0, 3, 2, 1, 0, 3, 2]].flatten.map { opacity[_1] }.pack("C*")
    assert_equal expected, image.data[:SMask].stream
  end

  def test_unclosed_tags_tokenize_in_linear_time
    Timeout.timeout(SECONDS) { Prawn::Text::Formatted::Parser.format("<a" * 200_000) }
  end

  def test_tokens_are_the_ones_the_parser_regex_finds
    pieces = ["<", ">", "a", "<a", "<b>", "</b>", "<link href='x'>", "</link>", "\n", "<color rgb='ff0000'>", "x>y", "é", "&lt;", " < ", "<2", "</"]
    random = Random.new(42)
    2_000.times do
      string = Array.new(random.rand(12)) { pieces.sample(random:) }.join
      assert_equal string.scan(Prawn::Text::Formatted::Parser::PARSER_REGEX), Prawn::Text::Formatted::Parser.tokens(string), string
    end
  end

  def test_lone_less_than_signs_tokenize_in_linear_time
    Timeout.timeout(SECONDS) { Prawn::Text::Formatted::Parser.format("a < " * 200_000) }
    Timeout.timeout(SECONDS) { Prawn::Text::Formatted::Parser.format("<b>a</b> < " * 50_000) }
  end

  def test_a_less_than_sign_that_opens_no_tag_stays_text
    texts = ->(string) { Prawn::Text::Formatted::Parser.format(string).map { [_1[:text], _1[:styles]] } }

    assert_equal [["a < b, 1<2 ", []], ["c", [:bold]], [" <3 <", []]], texts.call("a < b, 1<2 <b>c</b> <3 <")
    assert_equal [["x ", []], ["font", []]], texts.call("x <font")
  end

  def test_a_style_opened_again_and_again_stays_one_style
    fragments = Prawn::Text::Formatted::Parser.format("<b>alice" * 1_000)
    assert_equal [[:bold]], fragments.map { _1[:styles] }.uniq
  end

  def test_text_its_encoding_cannot_read_raises_an_error_naming_the_bytes
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    truncated = "caf\xC3 alice"
    calls = {
      text: -> { _1.text truncated },
      text_box: -> { _1.text_box truncated, at: [0, 700], width: 100 },
      formatted_text: -> { _1.formatted_text [{text: "alice "}, {text: truncated}] },
      draw_text: -> { _1.draw_text truncated, at: [0, 0] },
      width_of: -> { _1.width_of truncated },
      inline_format: -> { _1.text "<b>#{truncated}</b>", inline_format: true },
      indent_paragraphs: -> { _1.text truncated, indent_paragraphs: 20 },
      fallback_fonts: lambda do |document|
        document.font_families.update("DejaVu" => {normal: FONT})
        document.text truncated, fallback_fonts: ["DejaVu", "Helvetica"]
      end
    }
    message = 'Your document includes text that is not valid UTF-8: "\xC3" is not a character in it. ' \
      "Fix the encoding where the text comes from, or remove such bytes with String#scrub."
    raise_in = ->(font, call) { assert_raises(Prawn::Errors::IncompatibleStringEncoding) { Prawn::Document.new.tap { _1.font font }.then(&call) } }
    calls.each do |name, call|
      [FONT, "Helvetica"].each { |font| assert_equal message, raise_in.call(font, call).message, "#{name} in #{font}" }
    end
    utf16 = raise_in.call("Helvetica", -> { _1.text "a\x00b".dup.force_encoding(Encoding::UTF_16LE), inline_format: true })
    assert_includes utf16.message, "not valid UTF-16LE"
    [FONT, "Helvetica"].each do |font|
      shift_jis = raise_in.call(font, -> { _1.text "a\x81".dup.force_encoding(Encoding::Shift_JIS) })
      assert_includes shift_jis.message, 'not valid Shift_JIS: "\x81"', font
    end
    # Not text at all: Prawn raises the same.
    raise_in.call(FONT, -> { _1.formatted_text [{text: :alice}] })
  end

  def test_an_encrypted_identifier_tells_nothing_without_the_password
    invoice = lambda do |amount, password|
      Prawn::Document.new { text "Amount due: #{amount} EUR" }.tap { _1.encrypt_document(user_password: password) }.render
    end
    victim = invoice.call(4217, "alice's secret")[%r{/ID\s*\[\s*<(\h+)>}, 1]

    refute_equal victim, invoice.call(4217, "")[%r{/ID\s*\[\s*<(\h+)>}, 1]
    assert_equal victim, invoice.call(4217, "alice's secret")[%r{/ID\s*\[\s*<(\h+)>}, 1]
  end

  def test_pdf_a_metadata_refuses_what_xml_cannot_hold
    ["alice\u0001", "caf\xE9".b].each do |title|
      assert_raises(Prawn::Errors::PdfAViolation, title.inspect) { Prawn::Document.new(pdf_a: true, info: {Title: title}).render }
    end
  end

  def test_combined_pages_never_write_infinite_numbers
    box = "[0 0 #{"9" * 400}.0 100]"
    [{}, {page_size: [100, 100]}, {orientation: :landscape}].each do |options|
      combined = Gamba.combine([one_page_pdf(box)], **options)
      assert pdf_valid?(combined), options.inspect
      refute_match(/\b(?:NaN|Inf(?:inity)?)\b/, uncompressed(combined), options.inspect)
    end
  end

  private

  # Gamba::TrueType::File.new runs the hook before parsing, until unhold_parses.
  def held_parses(&hook)
    Gamba::TrueType::File.define_singleton_method(:new) do |bytes, **options|
      hook.call # rubocop:disable Performance/RedundantBlockCall -- yield here would call the block given to new
      super(bytes, **options)
    end
  end

  def unhold_parses
    Gamba::TrueType::File.singleton_class.remove_method(:new) if Gamba::TrueType::File.singleton_methods(false).include?(:new)
  end

  def png(idat, width: 1, height: 1, color_type: 0, bits: 8, extra: "".b)
    "\x89PNG\r\n\x1A\n".b + chunk("IHDR", [width, height, bits, color_type, 0, 0, 0].pack("NNCCCCC")) + extra +
      chunk("IDAT", idat) + chunk("IEND", "")
  end

  def chunk(type, data)
    [data.bytesize].pack("N") + type + data.b + [Zlib.crc32(type + data.b)].pack("N")
  end

  # What the block returns, and the bytes still held once it has run: what a cached parse keeps.
  # Ruby scans stacks conservatively, so a temporary left on one may count as kept: the input is built before, the
  # block runs on a thread of its own whose stack is gone by the time it is measured. A font shares its input's bytes.
  def retained_after
    GC.start
    before = ObjectSpace.memsize_of_all
    kept = Thread.new { yield }.value
    GC.start
    [kept, ObjectSpace.memsize_of_all - before]
  end

  # DejaVu Sans with one table replaced: the directory is rewritten to point at the new bytes, appended last.
  def font_with_table(tag, bytes)
    font = File.binread(FONT)
    record = (0...font.unpack1("@4 n")).map { |index| 12 + (index * 16) }.find { |offset| font.byteslice(offset, 4) == tag }
    font[record + 8, 8] = [font.bytesize, bytes.bytesize].pack("N2")
    font + bytes
  end

  def one_page_pdf(media_box)
    objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
      "<< /Type /Page /Parent 2 0 R /MediaBox #{media_box} /Contents 4 0 R >>", "<< /Length 8 >>\nstream\n0 0 m S \nendstream"]
    output = +"%PDF-1.7\n"
    offsets = objects.each_with_index.map do |body, index|
      output.bytesize.tap { output << "#{index + 1} 0 obj\n#{body}\nendobj\n" }
    end
    start = output.bytesize
    output << "xref\n0 #{objects.size + 1}\n0000000000 65535 f \n" << offsets.map { format("%010d 00000 n \n", _1) }.join
    output << "trailer\n<< /Size #{objects.size + 1} /Root 1 0 R >>\nstartxref\n#{start}\n%%EOF\n"
  end

  def uncompressed(pdf)
    Tempfile.create(["hostile", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.close
      output, status = Open3.capture2("qpdf", "--qdf", "--object-streams=disable", file.path, "-")
      assert status.success?
      output.b
    end
  end

  def pdf_valid?(pdf)
    Tempfile.create(["hostile", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.close
      _output, status = Open3.capture2e("qpdf", "--check", file.path)
      _draw, errors, = Open3.capture3("mutool", "draw", "-q", "-o", File::NULL, file.path)
      status.success? && !errors.match?(/error/i)
    end
  end
end
