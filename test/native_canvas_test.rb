# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# Lines and rectangles at fixed places on the page: crop marks around a card printed on a larger sheet.
class NativeCanvasTest < Minitest::Test
  def test_lines_and_rectangles_draw_as_prawn_draws_them_on_its_canvas
    native = Gamba.document(margin: 36) do |document|
      document.text "Alice"
      document.canvas do |canvas|
        canvas.line [20, 700], [40, 700]
        canvas.line [20, 680], [40, 660], line_width: 2, color: "cc0000"
        canvas.rectangle [60, 700], 100, 50, dash: [3, 2], opacity: 0.5
        canvas.rectangle [200, 700], 100, 50, dash: 1, line_width: 0.5
      end
      document.text "Bob"
    end
    prawn = Prawn::Document.new(margin: 36) do |pdf|
      pdf.text "Alice"
      pdf.canvas do
        pdf.stroke_line [20, 700], [40, 700]
        pdf.save_graphics_state do
          pdf.line_width 2
          pdf.stroke_color "cc0000"
          pdf.stroke_line [20, 680], [40, 660]
        end
        pdf.save_graphics_state do
          pdf.dash 3, space: 2
          pdf.transparent(0.5) { pdf.stroke_rectangle [60, 700], 100, 50 }
        end
        pdf.save_graphics_state do
          pdf.line_width 0.5
          pdf.dash 1
          pdf.stroke_rectangle [200, 700], 100, 50
        end
      end
      pdf.text "Bob"
    end

    differences = Gamba::PdfCheck.page_differences(prawn.render, native.to_s)

    assert_empty differences, "the pages differ:\n#{differences.join("\n")}"
  end

  # Prawn's own calls raise in a PDF/UA document: nothing a reader would see is drawn out of a tagged box.
  def test_what_a_canvas_draws_is_an_artifact_of_a_tagged_document
    font = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")
    skip CORPUS_MISSING_MESSAGE unless File.exist?(font)

    document = Gamba.document(pdf: :ua, lang: "en", info: {Title: "Card"}) do |yielded|
      yielded.register_font "DejaVu", normal: font
      yielded.style :default, font: "DejaVu"
      yielded.text "Card", role: :h1
      yielded.canvas { _1.rectangle [36, 700], 100, 50, dash: 1 }
    end

    assert_match(%r{/Artifact BMC\n.*re\n.*EMC}m, uncompressed(document.to_s))
  end

  def test_wrong_points_sizes_and_strokes_raise
    {
      -> { _1.line [0, 0], [1] } => "to is [1]: give a point, [x, y] in points from the page's bottom left corner",
      -> { _1.rectangle [0, 0], 0, 10 } => "a rectangle is 0 by 10: give its width and height in points, above 0",
      -> { _1.line [0, 0], [1, 1], width: 2 } => "unknown option :width: accepted options are :line_width, :color, :dash, :opacity",
      -> { _1.line [0, 0], [1, 1], dash: [1] } => "dash is [1]: give the length of a dash, or [dash, space], in points above 0",
      -> { _1.line [0, 0], [1, 1], opacity: 2 } => "opacity is 2: give a number from 0, transparent, to 1, opaque",
      -> { _1.line [0, 0], [1, 1], color: "#ff0000" } => "color is \"#ff0000\" (did you mean \"ff0000\"?): give an RGB hex such as \"1a2b3c\", [c, m, y, k] or a spot colour"
    }.each do |draw, message|
      error = assert_raises(ArgumentError) { Gamba.document { _1.canvas(&draw) } }

      assert_equal message, error.message
    end
  end

  private

  def uncompressed(pdf)
    Tempfile.create(["canvas", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.close
      Open3.capture2("qpdf", "--qdf", "--object-streams=disable", file.path, "-").first.b
    end
  end
end
