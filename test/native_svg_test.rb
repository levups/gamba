# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "stringio"
require "gamba/prawn"
require_relative "support/pdf_objects"

# SVG as a box of Gamba's own API: sized and aligned as an image is, drawn by prawn-svg at the size measured.
class NativeSvgTest < Minitest::Test
  DATA_DIRECTORY = File.join(Oracle::ROOT, "corpus/cache/prawn/data")
  # 200 by 100 user units, its label in Helvetica.
  CHART = <<~SVG
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100">
      <rect width="200" height="100" fill="#c2361b"/>
      <circle cx="150" cy="50" r="30" fill="#ffffff"/>
      <text x="10" y="60" font-size="30" font-family="sans-serif">Post</text>
    </svg>
  SVG
  LOGO = %(<svg xmlns="http://www.w3.org/2000/svg" width="120" height="40"><rect width="120" height="40" fill="#333333"/></svg>)
  Attachment = Struct.new(:download, :filename)

  def test_an_svg_draws_what_prawns_svg_draws_at_the_same_size_and_place
    [{width: 120}, {}].each do |size|
      native = Gamba.document { |document| document.svg CHART, **size }
      prawn = Prawn::Document.new { svg CHART, **size }

      assert_empty Gamba::PdfCheck.page_differences(prawn.render, native.to_s), size.inspect
      assert_in_delta prawn.cursor, native.prawn.cursor, 0.001
    end
  end

  def test_an_svg_keeps_its_own_size_unless_told_a_width_or_a_height_and_its_proportions_always
    assert_equal [[36.0, 716.0, 120.0, 40.0]], clips(Gamba.document { _1.svg LOGO })
    assert_equal [[36.0, 736.0, 60.0, 20.0]], clips(Gamba.document { _1.svg LOGO, width: 60 })
    assert_equal [[36.0, 736.0, 60.0, 20.0]], clips(Gamba.document { _1.svg LOGO, height: 20 })
    # Given both, it fits within them.
    assert_equal [[36.0, 736.0, 60.0, 20.0]], clips(Gamba.document { _1.svg LOGO, width: 60, height: 50 })
    assert_equal [[36.0, 746.0, 30.0, 10.0]], clips(Gamba.document { _1.svg LOGO, width: 60, height: 10 })
    # Units other than points, and a viewBox alone, which fills its box.
    assert_equal [[36.0, 727.65, 56.69, 28.35]], clips(Gamba.document { _1.svg LOGO.sub('width="120" height="40"', 'width="2cm" height="1cm"') })
    assert_equal [[36.0, 486.0, 540.0, 270.0]], clips(Gamba.document { _1.svg CHART })
    assert_equal [[36.0, 486.0, 540.0, 270.0]], clips(Gamba.document { _1.svg CHART.sub("viewBox", 'width="100%" height="100%" viewBox') })
  end

  def test_an_svg_is_never_wider_than_its_box_and_is_aligned_in_it
    document = Gamba.document(page_size: [372, 400]) do |yielded|
      yielded.row do |row|
        row.svg LOGO
        row.svg LOGO, height: 10, align: :center
        row.svg LOGO, height: 10, align: :right
      end
    end

    assert_equal [[36.0, 330.67, 100.0, 33.33], [171.0, 354.0, 30.0, 10.0], [306.0, 354.0, 30.0, 10.0]], clips(document)
  end

  # Its width is the size it is drawn at, not the width of its box: it is aligned in the whole width, as Prawn's
  # position: places it, on the page and in a stack, and the row its width reserves holds it whole.
  def test_an_svg_given_a_width_is_aligned_in_the_whole_width
    %i[center right].each do |align|
      prawn = Prawn::Document.new { svg LOGO, width: 60, position: align }
      native = Gamba.document { |document| document.svg LOGO, width: 60, align: }
      stacked = Gamba.document { |document| document.stack { |stack| stack.svg LOGO, width: 60, align: } }

      assert_empty Gamba::PdfCheck.page_differences(prawn.render, native.to_s), align.inspect
      assert_equal clips(prawn.render), clips(stacked), align.inspect
    end
    row = Gamba.document(page_size: [372, 400]) { |document| document.row { |cells| cells.svg LOGO, width: 60, align: :right } }

    assert_equal [[36.0, 344.0, 60.0, 20.0]], clips(row)
  end

  def test_what_follows_an_svg_starts_below_it_and_an_svg_too_high_for_the_rest_of_the_page_moves_to_the_next
    cursors = []
    document = Gamba.document do |yielded|
      yielded.svg LOGO
      cursors << yielded.prawn.cursor
      yielded.prawn.move_down 650
      yielded.svg LOGO
      cursors << yielded.prawn.cursor
    end

    assert_equal [680.0, 680.0], cursors
    assert_equal 2, document.prawn.page_count
    error = assert_raises(Prawn::Errors::CannotFit) { Gamba.document { _1.svg %(<svg viewBox="0 0 10 20"/>) } }
    assert_match(/\Apage 1: an SVG is 1080\.0 pt high, the page has 720\.0 pt/, error.message)
  end

  def test_an_svg_is_a_box_of_stacks_rows_grids_and_headers
    document = Gamba.document do |yielded|
      yielded.header { |header, _page| header.row { |row| row.svg LOGO, height: 20, align: :right } }
      yielded.stack(padding: 10, border_width: 1) { |stack| stack.svg LOGO, width: 60 }
      yielded.grid(columns: 3, gap: 10) { |grid| 3.times { grid.svg LOGO } }
      yielded.page_break
      yielded.text "Second page"
    end

    # The header's, drawn on each page once the pages are counted, come after the body's.
    assert_equal [[46.0, 706.0, 60.0, 20.0], [36.0, 656.0, 120.0, 40.0], [219.33, 656.0, 120.0, 40.0], [402.67, 656.0, 120.0, 40.0],
      [516.0, 736.0, 60.0, 20.0], [516.0, 736.0, 60.0, 20.0]], clips(document)
  end

  def test_an_svg_is_read_from_its_markup_a_path_an_io_or_an_attachment
    Tempfile.create(["logo", ".svg"]) do |file|
      file.write(LOGO)
      file.flush
      sources = [LOGO, "\xEF\xBB\xBF\n#{LOGO}".b, file.path, Pathname.new(file.path), File.open(file.path), StringIO.new(LOGO), Attachment.new(LOGO, "logo.svg")]
      sources.each do |source|
        assert_equal [[36.0, 716.0, 120.0, 40.0]], clips(Gamba.document { _1.svg source }), source.inspect
      end
    end
  end

  def test_text_outside_ascii_is_read_from_a_file_in_the_registered_fallback_font
    skip CORPUS_MISSING_MESSAGE unless File.directory?(DATA_DIRECTORY)
    Tempfile.create(["label", ".svg"]) do |file|
      file.write(%(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 20"><text y="15" font-family="Unknown">Résumé</text></svg>))
      file.flush
      document = Gamba.document { |yielded| dejavu(yielded).svg Pathname.new(file.path), fallback_font_name: "DejaVu" }

      glyphs = Gamba::PdfCheck.text_layout(document.to_s).first.glyphs

      assert_equal "Résumé", glyphs.map(&:first).join
      assert_equal ["DejaVuSans"], glyphs.map { _1[1] }.uniq
    end
  end

  def test_what_is_wrong_with_an_svg_says_which_and_why
    document = Gamba.document

    assert_raises_with(ArgumentError, "the SVG missing.svg is not found") { document.svg "missing.svg" }
    assert_raises_with(Gamba::Prawn::SVG::Document::InvalidSVGData, /\Aan SVG is not valid XML: /) { document.svg "<svg><rect></svg>" }
    assert_raises_with(Gamba::Prawn::SVG::Document::InvalidSVGData, "an SVG is a <html>, not an <svg>") { document.svg "<html/>" }
    assert_raises_with(Gamba::Prawn::SVG::Document::InvalidSVGData, %(an SVG has the viewBox "0 0 10": give four numbers, a width and a height above 0)) do
      document.svg %(<svg viewBox="0 0 10"/>)
    end
    assert_raises_with(ArgumentError, /\Aan SVG has no proportions of its own: give it a viewBox/) { document.svg %(<svg width="100%"/>) }
    Tempfile.create(["broken", ".svg"]) do |file|
      assert_raises_with(Gamba::Prawn::SVG::Document::InvalidSVGData, "the SVG #{file.path} holds no element") { document.svg file.path }
    end
    assert_raises_with(ArgumentError, /\Aunknown option :hight \(did you mean :height\?\)/) { document.svg LOGO, hight: 10 }
    assert_raises_with(ArgumentError, /\Aunknown option :position/) { document.svg LOGO, position: :right }
    assert_raises_with(ArgumentError, /\Aalign is :middle/) { document.svg LOGO, align: :middle }
    assert_raises_with(ArgumentError, /\Awarnings is :log/) { document.svg LOGO, warnings: :log }
    assert_raises_with(ArgumentError, "height is 0: give a height in points, above 0") { document.svg LOGO, height: 0 }
    assert_raises_with(ArgumentError, /\Agrow shares the width of a row/) { document.svg LOGO, grow: 1 }
  end

  def test_what_prawn_svg_cannot_draw_is_warned_raised_or_ignored_as_told
    svg = LOGO.sub("</svg>", "<blink/></svg>")

    assert_output(nil, "Gamba: an SVG is drawn without what it could not draw: Unknown tag 'blink'; ignoring\n") { Gamba.document { _1.svg svg } }
    assert_output(nil, "") { Gamba.document { _1.svg svg, warnings: :ignore } }
    assert_output(nil, "") { Gamba.document { _1.svg LOGO } }
    assert_raises_with(Gamba::Prawn::SVG::Document::Error, "an SVG is drawn without what it could not draw: Unknown tag 'blink'; ignoring") do
      Gamba.document { _1.svg svg, warnings: :raise }
    end
  end

  def test_an_svg_fetches_nothing_from_the_web_unless_told
    svg = LOGO.sub("</svg>", %(<image href="https://example.com/logo.png" width="10" height="10"/></svg>))

    assert_raises_with(Gamba::Prawn::SVG::Document::Error, %r{Error retrieving URL https://example.com/logo.png: No handler available}) { Gamba.document { _1.svg svg, warnings: :raise } }
  end

  def test_an_svg_is_a_figure_with_its_alternative_text_in_a_tagged_document
    skip CORPUS_MISSING_MESSAGE unless File.directory?(DATA_DIRECTORY)
    document = dejavu(Gamba.document(pdf: :ua, lang: "en", info: {Title: "Report"}))
    document.svg LOGO, alt: "Example SAS"
    document.svg LOGO, role: :artifact
    pdf = document.to_s
    reader = PdfObjects.new(pdf)
    root = reader.value(reader.value(reader.catalog["/StructTreeRoot"])["/K"]).first
    figures = Array(reader.value(root)["/K"]).map { reader.value(_1) }

    assert_equal [["/Figure", "u:Example SAS"]], figures.map { [_1["/S"], _1["/Alt"]] }
    assert_nil reader.marked_content_problem
    assert_raises_with(Prawn::Errors::PdfUaViolation, /alternative text/) { document.svg LOGO }
  end

  def test_pdf_a_takes_an_svg_whose_text_draws_in_an_embedded_font
    skip CORPUS_MISSING_MESSAGE unless File.directory?(DATA_DIRECTORY)
    error = assert_raises(Prawn::Errors::PdfAViolation) { dejavu(Gamba.document(pdf_a: true)).svg CHART }
    assert_equal "an SVG: PDF/A embeds every font, which Helvetica, a standard PDF font, cannot be: use a TrueType or OpenType font", error.message

    pdf = dejavu(Gamba.document(pdf_a: true)).svg(CHART.sub("sans-serif", "DejaVu")).to_s
    assert_nil Gamba::PdfCheck.invalidity(pdf)
    assert_nil Gamba::PdfCheck.pdf_a_failure(pdf) if system("which verapdf", out: File::NULL)
  end

  private

  def dejavu(document)
    document.register_font "DejaVu", normal: "#{DATA_DIRECTORY}/fonts/DejaVuSans.ttf"
    document.style :default, font: "DejaVu"
    document
  end

  # Each SVG drawn: [left, bottom, width, height] of the rectangle prawn-svg clips it to.
  def clips(document)
    pdf = document.is_a?(String) ? document : document.to_s
    uncompressed(pdf).scan(/^([\d.]+) ([\d.]+) m\n([\d.]+) [\d.]+ l\n[\d.]+ ([\d.]+) l\n[\d.]+ [\d.]+ l\nh\nW n$/).map do |left, bottom, right, top|
      [left, bottom, right.to_f - left.to_f, top.to_f - bottom.to_f].map { _1.to_f.round(2) }
    end
  end

  def uncompressed(pdf)
    Tempfile.create(["svg", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.flush
      Open3.capture2("qpdf", "--qdf", "--object-streams=disable", file.path, "-").first.b
    end
  end

  def assert_raises_with(error, message, &)
    raised = assert_raises(error, &)
    message.is_a?(Regexp) ? assert_match(message, raised.message) : assert_equal(message, raised.message)
  end
end
