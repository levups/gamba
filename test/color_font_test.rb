# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"
require "open3"
require "timeout"
require_relative "support/woff_bytes"

# Emoji from a COLR font drawn in colour: each layer a glyph of the font filled with its palette's colour. The
# fixture is a subset of Twemoji Mozilla (Apache 2.0, art CC BY 4.0, in Twemoji-LICENSE.txt), cut with fontTools'
# pyftsubset to the emoji these tests draw.
class ColorFontTest < Minitest::Test
  include WoffBytes

  FIXTURES = File.join(__dir__, "fixtures/fonts")
  EMOJI = File.join(FIXTURES, "Twemoji-Subset.ttf")
  DEJAVU = File.join(FIXTURES, "DejaVuSans-Subset.ttf")
  HEART = "❤"
  # Twemoji's heart is one layer of its palette's first colour, #DD2E44.
  HEART_RED = [221, 46, 68].freeze
  TEXT_BLUE = [51, 102, 204].freeze
  TEXT = "Avocado \u{1F600}\u{1F680} done #{HEART}"

  def setup
    @directory = Dir.mktmpdir
  end

  def teardown
    FileUtils.rm_rf(@directory)
  end

  def test_a_font_without_a_palette_draws_as_before
    plain = heart_page { font EMOJI }
    nil_palette = heart_page { font EMOJI, palette: nil }

    assert_equal plain, nil_palette
    refute_includes uncompressed(plain), "/Type3"
    refute painted?(plain, HEART_RED)
  end

  def test_a_font_without_colour_glyphs_is_unchanged_by_a_palette
    without = Prawn::Document.new(compress: true) { font(DEJAVU) { text "Avocado" } }.render
    with = Prawn::Document.new(compress: true) { font(DEJAVU, palette: 0) { text "Avocado" } }.render

    assert_equal without, with
  end

  def test_each_layer_is_filled_with_its_palette_colour_in_mupdf_and_poppler
    pdf = heart_page { font EMOJI, palette: 0 }

    assert_includes uncompressed(pdf), "/Type3"
    assert painted?(pdf, HEART_RED)
    assert painted?(pdf, HEART_RED, renderer: :poppler)
    refute painted?(pdf, TEXT_BLUE)
    assert_nil Oracle.invalidity(pdf)
  end

  def test_a_layer_in_the_foreground_colour_takes_the_text_colour
    font = font_with_heart_layer { |layer| layer[2, 2] = [Gamba::TrueType::ColorGlyphs::FOREGROUND].pack("n") }
    pdf = heart_page { font font, palette: 0 }

    assert painted?(pdf, TEXT_BLUE)
    refute painted?(pdf, HEART_RED)
  end

  def test_a_translucent_colour_paints_through_a_graphics_state
    font = font_with_palette_colour(0) { |color| color[3] = 128.chr }
    pdf = heart_page { font font, palette: 0 }

    assert_includes uncompressed(pdf), "/ca 0.50196"
    refute painted?(pdf, HEART_RED)
  end

  def test_emoji_extract_as_their_characters_among_the_text_of_another_font
    pdf = Prawn::Document.new do
      font_families.update("DejaVu" => {normal: DEJAVU}, "Emoji" => {normal: {file: EMOJI, palette: 0}})
      font "DejaVu"
      text TEXT, fallback_fonts: ["Emoji"]
    end.render

    assert_equal [[TEXT]], Gamba::PdfCheck.text_lines(pdf)
    # The space after the emoji is a glyph of DejaVu, drawn where the rocket's advance of one em ends.
    glyphs = Gamba::PdfCheck.text_layout(pdf).first.glyphs
    rocket = glyphs.index { _1.first == "\u{1F680}" }
    space, done = glyphs[rocket + 1], glyphs[rocket + 2]
    assert_equal [" ", "DejaVuSans"], space.first(2)
    assert_in_delta glyphs[rocket][3] + 12, space[3], 0.01
    assert_operator done[3], :>, space[3] + 3
    # Poppler reads the same characters, in order. Its word breaks are guesses from gaps, and the size it guesses
    # for a Type 3 font's glyphs from their widths: Poppler 26 joins the space after the emoji to the next word,
    # Poppler 24 does not, so spaces are left out of this comparison.
    poppler_text, = Open3.capture2("pdftotext", "-raw", "-", "-", stdin_data: pdf)
    assert_equal TEXT.delete(" "), poppler_text.strip.delete(" ")
  end

  def test_only_the_emoji_drawn_are_embedded
    pdf = uncompressed(Prawn::Document.new { font(EMOJI, palette: 0) { text "#{HEART}#{HEART} \u{1F600}" } }.render)
    procedures = pdf[%r{/CharProcs\s*<<(.*?)>>}m, 1].scan(%r{/g\d+}).uniq
    widths = pdf[%r{/Widths\s*\[(.*?)\]}m, 1].split.map(&:to_i)

    assert_equal 2, procedures.size
    # Each glyph procedure's d0 advance is the width the font declares for its code.
    assert_equal widths.sort, pdf.scan(/^(\d+) 0 d0$/).flatten.map(&:to_i).sort
  end

  def test_the_native_api_draws_in_colour_unless_told_not_to
    colored = Gamba.document do |document|
      document.register_font "Emoji", normal: EMOJI
      document.text HEART, font: "Emoji", size: 72
    end.to_s
    plain = Gamba.document do |document|
      document.register_font "Emoji", normal: EMOJI, palette: nil
      document.text HEART, font: "Emoji", size: 72
    end.to_s

    assert painted?(colored, HEART_RED)
    refute_includes uncompressed(plain), "/Type3"
  end

  def test_a_tagged_document_with_emoji_passes_pdf_ua_1_and_pdf_a_3a
    require_verapdf
    pdf = Gamba.document(pdf: :ua, pdf_a: :a, lang: "en", info: {Title: "Emoji"}) do |document|
      document.register_font "DejaVu", normal: DEJAVU
      document.register_font "Emoji", normal: EMOJI
      document.style :default, font: "DejaVu"
      document.fallback_fonts "Emoji"
      document.text TEXT, role: :h1
    end.to_s

    assert_nil Gamba::PdfCheck.pdf_a_failure(pdf, flavour: "ua1")
    assert_nil Gamba::PdfCheck.pdf_a_failure(pdf, flavour: "3a")
  end

  def test_a_palette_the_font_lacks_or_a_wrong_argument_is_refused
    error = assert_raises(Gamba::TrueType::Error) { Prawn::Document.new { font EMOJI, palette: 1 } }
    assert_match "No palette 1", error.message
    assert_raises(ArgumentError) { Prawn::Document.new { font EMOJI, palette: "dark" } }
  end

  def test_records_outside_the_font_are_refused
    past_glyphs = font_with_heart_layer { |layer| layer[0, 2] = [0xFFF0].pack("n") }
    past_palette = font_with_heart_layer { |layer| layer[2, 2] = [200].pack("n") }

    [past_glyphs, past_palette].each do |font|
      error = assert_raises(Gamba::TrueType::Error) { Prawn::Document.new { font font, palette: 0 } }
      assert_match "Malformed font", error.message
    end
  end

  # The heart's layer made a composite of 10,000 components naming a second composite of 10,000 components, each
  # naming an empty glyph: 100,000,000 glyphs to visit, refused before the budget's 20,000.
  def test_composites_fanning_out_to_empty_glyphs_are_refused_quickly
    font = font_with_fan_out(10_000)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    error = Timeout.timeout(30) { assert_raises(Gamba::TrueType::Error) { heart_page { font font, palette: 0 } } }

    assert_match "points each", error.message
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 10
  end

  # The variable Inter fixture given a COLR H, one layer of its own glyph, and a head whose extremes are those of
  # the default H: the instance's bolder H must still lie within the Type 3 font's box and its descriptor's.
  def test_a_variable_fonts_colour_glyphs_are_bounded_at_its_instance
    variable = File.binread(File.join(FIXTURES, "Inter-Variable-Subset.ttf"))
    default = Gamba::TrueType::File.new(variable)
    h = default.glyph_by_code["H".ord]
    tables = Array.new(variable.unpack1("@4 n")) { variable.unpack("@#{12 + (_1 * 16)} a4 x4 N2") }.to_h { |tag, offset, length| [tag, variable.byteslice(offset, length)] }
    tables["head"] = tables["head"].dup.tap { _1[36, 8] = default.default_glyph_data(h).byteslice(2, 8) }
    tables["COLR"] = [0, 1, 14, 20, 1, h, 0, 1, h, 0].pack("n2 N2 n n3 n2")
    tables["CPAL"] = [0, 1, 1, 1, 14, 0, 68, 46, 221, 255].pack("n4 N n C4")
    path = write_font(Gamba::TrueType::Subset.assemble(tables))
    pdf = uncompressed(Prawn::Document.new { font(path, variations: {wght: 900}, palette: 0) { text "H" } }.render)

    instance = Gamba::TrueType::File.new(variable, variations: {wght: 900})
    scale = 1000.0 / instance.header.units_per_em
    x_min, y_min, x_max, y_max = instance.glyph_data(h).unpack("@2 s>4")
    boxes = pdf.scan(%r{/FontBBox\s*\[([^\]]*)\]}).map { _1.first.split.map(&:to_f) }
    assert_equal 2, boxes.size
    boxes.each do |box|
      assert_operator box[0], :<=, x_min * scale
      assert_operator box[1], :<=, y_min * scale
      assert_operator box[2], :>=, x_max * scale
      assert_operator box[3], :>=, y_max * scale
    end
  end

  # Components placed as the glyf table says: an offset scaled by the component's transform when SCALED_COMPONENT_OFFSET
  # asks for it, and a component matching one of its points to one of the composite's.
  def test_components_are_placed_by_scaled_offsets_and_matched_points
    layer = heart_layer_glyph
    scaled, unscaled, matched, offset = spare_glyphs(4, layer)
    composite = ->(*components) { [-1, 0, 0, 0, 0].pack("s>5") + components.join }
    half = [8192].pack("s>")
    path = font_with_glyphs({
      scaled => composite.call([0x080B, layer, 400, 0].pack("n2 s>2") + half),
      unscaled => composite.call([0x000B, layer, 200, 0].pack("n2 s>2") + half),
      matched => composite.call([0x0023, layer, 300, 50].pack("n2 s>2"), [0x0000, layer, 0, 0].pack("n2 C2")),
      offset => composite.call([0x0023, layer, 300, 50].pack("n2 s>2"), [0x0003, layer, 300, 50].pack("n2 s>2"))
    })
    file = Gamba::TrueType::File.new(File.binread(path))
    operators = ->(glyph) { Gamba::TrueType::GlyphPath.new(file, 100_000).operators(glyph) }

    assert_equal operators.call(unscaled), operators.call(scaled)
    assert_equal operators.call(offset), operators.call(matched)
  end

  # DejaVu kerns A and V. Made colour glyphs, they are drawn unkerned: they are measured unkerned too, with Prawn's
  # kerning and with GPOS, so that aligned and justified lines lie where they are drawn.
  def test_colour_glyphs_are_measured_as_they_are_drawn
    bytes = File.binread(DEJAVU)
    a, v = Gamba::TrueType::File.new(bytes).glyph_by_code.values_at("A".ord, "V".ord).sort
    tables = tables_of(bytes)
    tables["COLR"] = [0, 2, 14, 26, 2, a, 0, 1, v, 1, 1, a, 0, v, 0].pack("n2 N2 n n6 n4")
    tables["CPAL"] = [0, 1, 1, 1, 14, 0, 68, 46, 221, 255].pack("n4 N n C4")
    path = write_font(Gamba::TrueType::Subset.assemble(tables))

    [{}, {features: %i[kern]}].each do |options|
      document = Prawn::Document.new
      document.font(DEJAVU, **options)
      refute_equal document.width_of("AVAV"), document.width_of("AVAV", kerning: true)
      document.font(path, palette: 0, **options)
      assert_equal document.width_of("AVAV"), document.width_of("AVAV", kerning: true)
      assert_equal document.width_of("AV") * 2, document.width_of("AVAV", kerning: true)
      assert_equal [[:c0, "!\"!\""]], document.font.encode_text("AVAV", kerning: true)
    end
  end

  # Spans and table cells take a registered family's palette, as a text's font: does.
  def test_a_registered_family_draws_in_colour_in_spans_and_table_cells
    span = Gamba.document(page_size: [100, 100], margin: 0) do |document|
      document.register_font "Emoji", normal: EMOJI
      document.text [{text: HEART, font: "Emoji", size: 60}]
    end.to_s
    cell = Gamba.document(page_size: [100, 100], margin: 0) do |document|
      document.register_font "Emoji", normal: EMOJI
      document.table [{mood: HEART}], columns: {mood: {title: HEART}}, cell: {font: "Emoji", size: 30}, header: {weight: :normal}
    end.to_s

    [span, cell].each do |pdf|
      assert_includes uncompressed(pdf), "/Type3"
      assert painted?(pdf, HEART_RED)
    end
  end

  # Gamba's API reads every font's COLR table unasked: one it cannot draw leaves the font drawing its plain glyphs,
  # whole or glyph by glyph, where palette: given raises.
  def test_gambas_default_palette_draws_the_plain_glyphs_of_colour_tables_it_cannot_draw
    bytes = File.binread(DEJAVU)
    a, v = Gamba::TrueType::File.new(bytes).glyph_by_code.values_at("A".ord, "V".ord).sort
    cpal = [0, 1, 1, 1, 14, 0, 68, 46, 221, 255].pack("n4 N n C4")
    past_palette = write_font(Gamba::TrueType::Subset.assemble(tables_of(bytes).merge("COLR" => [0, 1, 14, 20, 1, a, 0, 1, a, 5].pack("n2 N2 n n3 n2"), "CPAL" => cpal)))
    truncated = Gamba::TrueType::File.new(bytes).glyph_by_code["Z".ord]
    truncated_layer = font_with_glyphs(
      {truncated => [1, 0, 0, 10, 10, 5].pack("s>5 n")},
      {"COLR" => [0, 2, 14, 26, 2, a, 0, 1, v, 1, 1, truncated, 0, v, 0].pack("n2 N2 n n6 n4"), "CPAL" => cpal},
      from: DEJAVU
    )

    native = Gamba.document { |document| document.register_font("Body", normal: past_palette).text("AVA", font: "Body") }.to_s
    refute_includes uncompressed(native), "/Type3"
    assert_raises(Gamba::TrueType::Error) { Prawn::Document.new { font past_palette, palette: 0 } }

    native = Gamba.document { |document| document.register_font("Body", normal: truncated_layer).text("AVA", font: "Body") }.to_s
    assert_includes uncompressed(native), "/Type3"
    assert_raises(Gamba::TrueType::Error) { Prawn::Document.new { font(truncated_layer, palette: 0) { text "AVA" } }.render }
  end

  # A base glyph record of no layers paints nothing: its character keeps its plain outline.
  def test_a_colour_glyph_of_no_layers_draws_its_outline
    bytes = File.binread(DEJAVU)
    a, v = Gamba::TrueType::File.new(bytes).glyph_by_code.values_at("A".ord, "V".ord).sort
    tables = tables_of(bytes)
    tables["COLR"] = [0, 2, 14, 26, 1, a, 0, 0, v, 0, 1, v, 0].pack("n2 N2 n n6 n2")
    tables["CPAL"] = [0, 1, 1, 1, 14, 0, 68, 46, 221, 255].pack("n4 N n C4")
    path = write_font(Gamba::TrueType::Subset.assemble(tables))

    document = Prawn::Document.new
    document.font(path, palette: 0)
    assert_equal [0, :c0, 0], document.font.encode_text("AVA").map(&:first)
  end

  # A format 10 cmap maps 32-bit codes, past Unicode: none can be typed, so none draws in colour.
  def test_codes_past_unicode_are_no_colour_glyphs
    tables = tables_of(File.binread(EMOJI))
    heart = Gamba::TrueType::File.new(File.binread(EMOJI)).glyph_by_code[HEART.ord]
    tables["cmap"] = [0, 1, 3, 10, 12].pack("n4 N") + [10, 0, 22, 0, 0x110000, 1, heart].pack("n2 N4 n")
    path = write_font(Gamba::TrueType::Subset.assemble(tables))

    Prawn::Document.new { font path, palette: 0 }
  end

  # The points every colour glyph of a font draws are bounded by its size, not by a fixed count: 150 glyphs of 19,000
  # points each, 2,850,000 in all, are allowed a font of two million bytes, but not a WOFF of a few kilobytes that
  # unpacks to it.
  def test_a_fonts_colour_glyphs_draw_within_a_budget_of_its_size
    glyph_count = tables_of(File.binread(EMOJI))["maxp"].unpack1("@4 n")
    empty, fan_out, padding = glyph_count, glyph_count + 1, glyph_count + 2
    bases = Array.new(150) { glyph_count + 3 + _1 }
    components = Array.new(18_999) { |index| [(index < 18_998) ? 0x22 : 0x02, empty, 0, 0].pack("n2 c2") }.join
    colr = [0, bases.size, 14, 14 + (bases.size * 6), 1].pack("n2 N2 n") + bases.flat_map { [_1, 0, 1] }.pack("n*") + [fan_out, 0].pack("n2")
    path = font_with_glyphs(
      {empty => "".b, fan_out => [-1, 0, 0, 0, 0].pack("s>5") + components, padding => "\x00".b * 2_000_000, **bases.to_h { [_1, "".b] }},
      {"COLR" => colr}
    )
    font = File.binread(path)
    color_glyphs = Gamba::TrueType::File.new(font).color_glyphs(0)
    bases.each { color_glyphs.procedure(_1) }

    woff_colors = Gamba::TrueType::File.new(woff_bytes(font)).color_glyphs(0)
    error = assert_raises(Gamba::TrueType::Error) { bases.each { woff_colors.procedure(_1) } }
    assert_match "more in all", error.message
  end

  private

  # A copy of the fixture whose heart layer's glyph lists `count` times a composite that lists `count` times an empty
  # glyph.
  def font_with_fan_out(count)
    layer = heart_layer_glyph
    composite, empty = spare_glyphs(2, layer)
    fan_out = ->(component) { [-1, 0, 0, 512, 512].pack("s>5") + Array.new(count) { |index| [(index < count - 1) ? 0x22 : 0x02, component, 0, 0].pack("n2 c2") }.join }
    font_with_glyphs({layer => fan_out.call(composite), composite => fan_out.call(empty), empty => "".b})
  end

  def tables_of(bytes)
    Array.new(bytes.unpack1("@4 n")) { bytes.unpack("@#{12 + (_1 * 16)} a4 x4 N2") }.to_h { |tag, offset, length| [tag, bytes.byteslice(offset, length)] }
  end

  # The glyph the heart's first COLR layer draws.
  def heart_layer_glyph
    bytes = File.binread(EMOJI)
    colr = tables_of(bytes)["COLR"]
    heart = Gamba::TrueType::File.new(bytes).glyph_by_code[HEART.ord]
    base_count, base_offset, layer_offset = colr.unpack("@2 n N2")
    first_layer = Array.new(base_count) { colr.unpack("@#{base_offset + (_1 * 6)} n2") }.assoc(heart).last
    colr.unpack1("@#{layer_offset + (first_layer * 4)} n")
  end

  # Glyphs of the fixture that neither the heart nor this layer draws, free to rewrite.
  def spare_glyphs(count, layer)
    file = Gamba::TrueType::File.new(File.binread(EMOJI))
    ((1...file.glyph_count).to_a - [layer, file.glyph_by_code[HEART.ord]]).last(count)
  end

  # A copy of the fixture with these glyphs' glyf data replaced or added, the glyf table rewritten with long offsets,
  # and these tables replaced.
  def font_with_glyphs(data_by_glyph, table_by_tag = {}, from: EMOJI)
    tables = tables_of(File.binread(from)).merge(table_by_tag)
    glyph_count = tables["maxp"].unpack1("@4 n")
    short = tables["head"].unpack1("@50 s>").zero?
    offsets = short ? tables["loca"].unpack("n*").map { _1 * 2 } : tables["loca"].unpack("N*")
    glyphs = Array.new([glyph_count, data_by_glyph.keys.max + 1].max) { |glyph| data_by_glyph.fetch(glyph) { tables["glyf"].byteslice(offsets[glyph], offsets[glyph + 1] - offsets[glyph]) } }
    tables["maxp"] = tables["maxp"].dup.tap { _1[4, 2] = [glyphs.size].pack("n") }
    glyf = glyphs.map { _1 + ("\x00".b * (_1.bytesize % 2)) }
    tables["loca"] = glyf.each_with_object([0]) { |glyph, locations| locations << (locations.last + glyph.bytesize) }.pack("N*")
    tables["glyf"] = glyf.join
    tables["head"] = tables["head"].dup.tap { _1[50, 2] = [1].pack("s>") }
    write_font(Gamba::TrueType::Subset.assemble(tables))
  end

  def heart_page(&)
    Prawn::Document.new(page_size: [100, 100], margin: 0) do
      instance_eval(&)
      fill_color "3366CC"
      text HEART, size: 90
    end.render
  end

  # The colours of a page's pixels, rendered at a low resolution, edges blending to other colours included.
  def colors_of(pdf, renderer: :mupdf)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "page.pdf")
      File.binwrite(path, pdf)
      if renderer == :mupdf
        system("mutool", "draw", "-q", "-r", "36", "-o", File.join(directory, "page.ppm"), path, exception: true, err: File::NULL)
      else
        system("pdftoppm", "-r", "36", path, File.join(directory, "page"), exception: true, err: File::NULL)
      end
      image = File.binread(Dir[File.join(directory, "*.ppm")].first)
      header = image.match(/\AP6\s+(\d+)\s+(\d+)\s+255\s/)
      image.byteslice(header.end(0)..).unpack("C*").each_slice(3).to_a.uniq
    end
  end

  def uncompressed(pdf)
    path = File.join(@directory, "compressed.pdf")
    File.binwrite(path, pdf)
    output, = Open3.capture2("qpdf", "--qdf", "--object-streams=disable", path, "-", binmode: true)
    output
  end

  # Whether a pixel of the page has this colour, give or take the rounding of each renderer.
  def painted?(pdf, color, renderer: :mupdf)
    colors_of(pdf, renderer:).any? { |pixel| pixel.zip(color).all? { |channel, expected| (channel - expected).abs <= 2 } }
  end

  # A copy of the fixture with the heart's COLR layer record (glyph, palette index) changed.
  def font_with_heart_layer
    bytes = File.binread(EMOJI)
    colr = table_offset(bytes, "COLR")
    heart = Gamba::TrueType::File.new(bytes).glyph_by_code[HEART.ord]
    base_count, base_offset, layer_offset = bytes.unpack("@#{colr + 2} n N2")
    first_layer = Array.new(base_count) { bytes.unpack("@#{colr + base_offset + (_1 * 6)} n2") }.assoc(heart).last
    position = colr + layer_offset + (first_layer * 4)
    layer = bytes.byteslice(position, 4)
    yield layer
    bytes[position, 4] = layer
    write_font(bytes)
  end

  # A copy of the fixture with a colour of its palette changed: blue, green, red, alpha.
  def font_with_palette_colour(index)
    bytes = File.binread(EMOJI)
    cpal = table_offset(bytes, "CPAL")
    position = cpal + bytes.unpack1("@#{cpal + 8} N") + (index * 4)
    color = bytes.byteslice(position, 4)
    yield color
    bytes[position, 4] = color
    write_font(bytes)
  end

  def table_offset(bytes, tag)
    Array.new(bytes.unpack1("@4 n")) { bytes.unpack("@#{12 + (_1 * 16)} a4 x4 N") }.assoc(tag).last
  end

  def write_font(bytes)
    path = File.join(@directory, "emoji-#{bytes.hash}.ttf")
    File.binwrite(path, bytes)
    path
  end
end
