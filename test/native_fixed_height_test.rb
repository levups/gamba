# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"
require "open3"

# Boxes given a height: their content aligned in it, texts shrunk to fit it, corners rounded.
class NativeFixedHeightTest < Minitest::Test
  LABEL_SIZE = [288, 432].freeze
  LABELS = [
    {brand: "Alice Audio", name: "Floorstanding speaker Alice Évo X N°4, satin walnut, the pair, with magnetic grilles", mpn: "AL-EVO-X4-NOY", url: "https://example.com/p/1"},
    {brand: "Bob", name: "Cable", mpn: "B-1", url: "https://example.com/p/2"},
    {brand: "Example Corporation International", name: "Turntable", mpn: "EXAMPLECORPORATIONTURNTABLE2026", url: "https://example.com/p/3"}
  ].freeze
  FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")
  MESSAGES = ["Hello Alice, your order left the café this morning.", "Thanks!"].freeze

  # A 4x6 in label of a product, as Prawn code draws it in grid zones of bounding boxes, and as boxes of a height.
  def test_a_label_of_boxes_given_a_height_draws_what_prawn_draws_in_bounding_boxes
    native = native_labels

    assert_same_pages prawn_labels, native.to_s
    sizes = font_sizes(native.to_s)

    assert_operator sizes[["F", 1]], :<, 25, "the long name shrinks"
    assert_equal 25, sizes[["C", 2]], "the short name keeps its size"
  end

  def test_a_label_in_a_registered_font_without_its_features_draws_what_prawn_draws
    skip CORPUS_MISSING_MESSAGE unless File.exist?(FONT)

    assert_same_pages prawn_labels(FONT), native_labels(FONT).to_s
  end

  # Chat bubbles: a rounded background without a border, as Prawn's fill_rounded_rectangle draws it.
  def test_a_rounded_background_without_a_border_draws_what_prawn_fill_rounded_rectangle_draws
    native = Gamba.document(page_size: LABEL_SIZE, margin: 12) do |document|
      document.stack(gap: 8) do |thread|
        MESSAGES.each do |message|
          thread.stack(height: 60, valign: :center, background: "DCF8C6", radius: 6) { _1.text message, size: 12, align: :center }
        end
      end
    end
    prawn = Prawn::Document.new(page_size: LABEL_SIZE, margin: 12) do |pdf|
      MESSAGES.each_with_index do |message, index|
        pdf.move_down 8 unless index.zero?
        pdf.bounding_box([0, pdf.cursor], width: pdf.bounds.width, height: 60) do
          pdf.fill_color "DCF8C6"
          pdf.fill_rounded_rectangle [0, pdf.bounds.height], pdf.bounds.width, pdf.bounds.height, 6
          pdf.fill_color "000000"
          pdf.text message, size: 12, align: :center, valign: :center
        end
      end
    end

    assert_same_pages prawn.render, native.to_s
  end

  def test_a_text_is_aligned_where_prawn_text_box_aligns_it_whether_it_shrinks_or_not
    %i[top center bottom].each do |valign|
      prawn = Prawn::Document.new(margin: 0) { text_box "Alice", at: [0, bounds.top], height: 100, size: 20, valign: }.render

      [{}, {overflow: :shrink_to_fit}].each do |shrinking|
        native = Gamba.document(margin: 0) { _1.stack(height: 100, valign:) { |stack| stack.text "Alice", size: 20, **shrinking } }

        assert_equal pages(prawn), pages(native.to_s), "valign: #{valign.inspect} #{shrinking}"
      end
    end
  end

  def test_a_text_that_shrinks_is_drawn_where_and_as_large_as_prawn_text_box_draws_it
    long = "Alice and Bob " * 30
    %i[top center bottom].each do |valign|
      prawn = Prawn::Document.new(margin: 0) do
        text_box long, at: [0, bounds.top], height: 100, size: 20, leading: 2, valign:, overflow: :shrink_to_fit, min_font_size: 3
      end
      native = Gamba.document(margin: 0) { _1.stack(height: 100, valign:) { |stack| stack.text long, size: 20, leading: 2, overflow: :shrink_to_fit, min_size: 3 } }

      assert_operator glyphs(native.to_s).first[2], :<, 20
      assert_equal pages(prawn.render), pages(native.to_s), "valign: #{valign.inspect}"
    end
  end

  def test_a_text_that_shrinks_leaves_room_for_the_gap_below_it_and_takes_the_room_the_last_child_does_not_draw
    long = "Alice " * 40
    followed = Gamba.document(margin: 0, page_size: [200, 200]) do |yielded|
      yielded.stack(height: 60) do |stack|
        stack.text long, overflow: :shrink_to_fit, leading: 4
        stack.stack(height: 10, background: "000000") {}
      end
    end
    footer_size = lambda do |leading|
      document = Gamba.document(margin: 0, page_size: [200, 200]) do |yielded|
        yielded.stack(height: 30) do |stack|
          stack.text "Alice " * 20, overflow: :shrink_to_fit
          stack.text "footer", leading:
        end
      end
      glyphs(document.to_s).first[2]
    end
    bottom = rectangles(followed.to_s).first

    assert_operator bottom[1], :>=, 200 - 60 - 0.01, "the box below the text stays in the stack"
    assert_equal footer_size.call(0), footer_size.call(14), "the leading below the footer is not drawn"
  end

  def test_other_boxes_are_aligned_by_their_height_and_each_child_of_a_row_on_its_own
    document = Gamba.document(margin: 0, page_size: [400, 400]) do |yielded|
      yielded.stack(height: 100, valign: :bottom) { _1.stack(height: 40, background: "eeeeee") {} }
      yielded.row(height: 100, valign: :center) do |row|
        row.stack(height: 40, background: "dddddd") {}
        row.stack(height: 60, background: "cccccc") {}
      end
    end

    assert_equal [[0.0, 300.0, 400.0, 40.0], [0.0, 230.0, 200.0, 40.0], [200.0, 220.0, 200.0, 60.0]], rectangles(document.to_s)
  end

  def test_a_box_given_a_height_keeps_it_and_moves_whole_to_the_next_page
    document = Gamba.document(margin: 0, page_size: [200, 200]) do |yielded|
      yielded.stack(height: 150) { _1.text "Alice" }
      yielded.stack(height: 100, padding: 10) { _1.text "Bob" }
      yielded.text "after"
    end
    lines = Oracle.text_layout(document.to_s).map { |page| page.glyphs.group_by(&:last).transform_values { _1.map(&:first).join }.invert }

    assert_equal %w[Alice], lines[0].keys
    assert_equal %w[Bob after], lines[1].keys
    assert_operator lines[1]["after"], :>, 100
  end

  def test_a_cell_given_a_height_keeps_it_in_a_taller_line_and_a_stretched_cell_aligns_its_content
    document = Gamba.document(margin: 0, page_size: [400, 400]) do |yielded|
      yielded.grid(columns: 3) do |grid|
        grid.stack(height: 100) { _1.text "tall" }
        grid.stack(height: 40, background: "eeeeee") { _1.text "short" }
        grid.stack(valign: :bottom, background: "dddddd") { _1.text "low" }
      end
    end
    prawn = Prawn::Document.new(margin: 0, page_size: [400, 400])
    prawn.text_box "low", at: [2 * 400 / 3.0, 400], width: 400 / 3.0, height: 100, valign: :bottom

    assert_equal pages(prawn.render).flatten(1).last, glyphs(document.to_s).find { _1.first == "w" }
    assert_equal [[133.33, 360.0, 133.33, 40.0], [266.67, 300.0, 133.33, 100.0]], rectangles(document.to_s)
  end

  def test_texts_that_shrink_share_the_height_the_other_children_leave
    long = "Alice " * 40
    document = Gamba.document(margin: 0, page_size: [200, 400]) do |yielded|
      yielded.stack(height: 200, gap: 10) do |stack|
        stack.text "Title", size: 20
        stack.text long, overflow: :shrink_to_fit
        stack.text long, overflow: :shrink_to_fit, size: 30
      end
    end
    title_size, *shrunk_sizes = glyphs(document.to_s).map { _1[2] }.uniq

    assert_equal 20, title_size
    assert_equal 1, shrunk_sizes.size, "both shrink to the same room"
    assert_operator shrunk_sizes.first, :<, 12
  end

  def test_content_higher_than_the_box_raises_unless_a_text_in_it_can_shrink
    too_high = assert_raises(Prawn::Errors::CannotFit) { Gamba.document { _1.stack(height: 20) { |stack| stack.text "Alice\nBob\nCarol" } }.to_s }
    row = assert_raises(Prawn::Errors::CannotFit) { Gamba.document { _1.row(height: 20, padding: 5) { |stack| stack.qr_code "alice", size: 20 } }.to_s }
    long = "Alice " * 200
    least = assert_raises(Prawn::Errors::CannotFit) { Gamba.document { _1.stack(height: 20) { |stack| stack.text long, overflow: :shrink_to_fit, min_size: 8 } }.to_s }

    assert_match(/\Apage 1: a stack given a height holds \d+\.\d pt more than its 20 pt let in\z/, too_high.message)
    assert_equal "page 1: a row given a height holds 10 pt more than its 20 pt let in", row.message
    assert_equal "page 1: the text \"Alice Alice Alice Alice Alice \" does not fit in 20.0 pt, even shrunk to its least size", least.message
    shrunk = Gamba.document { _1.stack(height: 20) { |stack| stack.text "Alice " * 30, overflow: :shrink_to_fit } }

    assert_operator glyphs(shrunk.to_s).first[2], :<, 12
  end

  def test_the_errors_of_texts_that_shrink_name_what_does_not_fit
    filled = assert_raises(Prawn::Errors::CannotFit) do
      Gamba.document do |document|
        document.stack(height: 30) do |stack|
          stack.text "Alice\nBob\nCarol"
          stack.text "Dave", overflow: :shrink_to_fit
        end
      end
    end
    wide = assert_raises(Prawn::Errors::CannotFit) do
      Gamba.document do |document|
        document.row(height: 72) do |row|
          row.text "W", width: 20, size: 25, overflow: :shrink_to_fit
          row.text "rest"
        end
      end
    end

    assert_match(/\Apage 1: a stack given a height holds \d+\.\d pt more than its 30 pt let in, before its texts that shrink\z/, filled.message)
    assert_equal "page 1: the text \"W\" has a glyph wider than its 20 pt at its own size", wide.message
  end

  def test_a_line_that_prawn_lets_run_a_hair_past_its_box_fits
    Gamba.document { _1.row(height: 11.09995) { |row| row.text "Alice", size: 12, overflow: :shrink_to_fit } }.to_s
    Gamba.document { _1.stack(height: 11.09995) { |stack| stack.text "Alice", size: 12, overflow: :shrink_to_fit } }.to_s
  end

  def test_a_radius_wider_than_half_the_box_is_cut_to_half_its_shorter_side
    wide = Gamba.document(margin: 0) { _1.stack(height: 20, background: "000000", radius: 50) { |stack| stack.text "Alice" } }
    half = Gamba.document(margin: 0) { _1.stack(height: 20, background: "000000", radius: 10) { |stack| stack.text "Alice" } }

    assert_same_pages half.to_s, wide.to_s
  end

  def test_a_rounded_box_without_height_draws_a_valid_pdf
    [{background: "000000"}, {border_width: 1}].each do |decoration|
      document = Gamba.document { _1.stack(radius: 4, **decoration) {} }

      assert_nil Gamba::PdfCheck.invalidity(document.to_s), decoration.inspect
    end
  end

  def test_wrong_heights_alignments_radii_and_shrinking_texts_raise
    {
      "height is 0: give a height in points, above 0" => -> { _1.stack(height: 0) {} },
      "valign is :middle: accepted alignments are :top, :center, :bottom" => -> { _1.row(valign: :middle) {} },
      "radius is -1: give a radius in points, 0 or more" => -> { _1.grid(columns: 1, radius: -1) {} },
      "radius is NaN: give a radius in points, 0 or more" => -> { _1.stack(radius: Float::NAN) {} },
      "height is Infinity: give a height in points, above 0" => -> { _1.stack(height: Float::INFINITY) {} },
      "padding leaves no room in a height of 20 pt: its top and bottom are 20 pt" => -> { _1.stack(height: 20, padding: 10) {} },
      "overflow is :truncate: accepted overflows are :shrink_to_fit" => -> { _1.stack(height: 10) { |stack| stack.text "A", overflow: :truncate } },
      "min_size is Infinity: give a size in points, above 0" => -> { _1.stack(height: 10) { |stack| stack.text "A", overflow: :shrink_to_fit, min_size: Float::INFINITY } },
      "min_size is 0: give a size in points, above 0" => -> { _1.stack(height: 10) { |stack| stack.text "A", overflow: :shrink_to_fit, min_size: 0 } },
      "#{Gamba::Layout::Text::SHRINKING_NEEDS_A_HEIGHT}, not on the document" => -> { _1.text "A", overflow: :shrink_to_fit },
      Gamba::Layout::Text::SHRINKING_NEEDS_A_HEIGHT => -> { _1.stack { |stack| stack.text "A", overflow: :shrink_to_fit } },
      "#{Gamba::Layout::Text::SHRINKING_NEEDS_A_HEIGHT}, as a cell of the grid" => -> { _1.grid(columns: 1, height: 10) { |grid| grid.text "A", overflow: :shrink_to_fit } }
    }.each do |message, block|
      assert_equal message, assert_raises(ArgumentError) { Gamba.document(&block) }.message
    end
  end

  private

  def pages(pdf)
    Oracle.text_layout(pdf).map(&:glyphs)
  end

  def glyphs(pdf)
    pages(pdf).flatten(1)
  end

  # The rectangles filled on the pages, [left, bottom, width, height].
  def rectangles(pdf)
    Tempfile.create(["boxes", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.flush
      uncompressed = Open3.capture2("qpdf", "--qdf", "--object-streams=disable", file.path, "-").first.b
      uncompressed.scan(/([\d.]+) ([\d.]+) ([\d.]+) ([\d.]+) re\nf/).map { |numbers| numbers.map { _1.to_f.round(2) } }
    end
  end

  # Kerning and ligatures off, as Prawn draws a font registered without them.
  def native_labels(font = nil)
    Gamba.document(page_size: LABEL_SIZE, margin: 0) do |document|
      document.register_font "Label", normal: font, features: [] if font
      document.style :zone, size: 25, align: :center, overflow: :shrink_to_fit, font: font && "Label"
      LABELS.each_with_index do |label, index|
        document.page_break unless index.zero?
        document.stack(height: 72, valign: :center) { _1.text label[:brand], style: :zone }
        document.stack(height: 72, valign: :center, background: "000000", border_width: 1, radius: 1.5) do |name|
          name.text label[:name], style: :zone, color: "FFFFFF"
        end
        document.stack(height: 72, valign: :center) { _1.text label[:mpn], style: :zone }
        document.qr_code label[:url], level: :h, size: 216, align: :center
      end
    end
  end

  def prawn_labels(font = nil)
    zones = {brand: [[0, 0], [1, 0]], name: [[2, 0], [3, 0]], mpn: [[4, 0], [5, 0]]}
    Prawn::Document.new(page_size: LABEL_SIZE, margin: 0) do |pdf|
      pdf.font font if font
      LABELS.each_with_index do |label, index|
        pdf.start_new_page unless index.zero?
        pdf.define_grid(columns: 1, rows: 12, gutter: 0)
        pdf.font_size 25
        zones.each do |zone, coordinates|
          background, color = (zone == :name) ? %w[000000 FFFFFF] : %w[FFFFFF 000000]
          pdf.grid(*coordinates).bounding_box do
            if background != "FFFFFF"
              pdf.stroke do
                pdf.fill_color background
                pdf.fill_and_stroke_rounded_rectangle [pdf.cursor - pdf.bounds.height, pdf.cursor], pdf.bounds.width, pdf.bounds.height, 1.5
                pdf.fill_color "000000"
              end
            end
            pdf.bounding_box [0, pdf.bounds.height], width: pdf.bounds.width, height: pdf.bounds.height do
              pdf.text label[zone], inline_format: true, overflow: :shrink_to_fit, color:, align: :center, valign: :center
            end
          end
        end
        pdf.grid([6, 0], [11, 0]).bounding_box do
          pdf.bounding_box [0, pdf.bounds.height], width: pdf.bounds.width, height: pdf.bounds.height do
            pdf.qr_code(label[:url], size: pdf.bounds.height, position: :center, level: :h)
          end
        end
      end
    end.render
  end

  def assert_same_pages(expected, actual)
    differences = Gamba::PdfCheck.page_differences(expected, actual)

    assert_empty differences, "the pages differ:\n#{differences.join("\n")}"
  end

  # The size of the first glyph of each character on each page, keyed by [character, page number].
  def font_sizes(pdf)
    sizes = {}
    Oracle.text_layout(pdf).each.with_index(1) do |page, number|
      page.glyphs.each { |glyph| sizes[[glyph[0], number]] ||= glyph[2] }
    end
    sizes
  end
end
