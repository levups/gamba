# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/pdf_objects"
require "gamba/prawn"

# debug: true draws the margins, the outline of every box and the baselines of text over each page, and moves
# nothing.
class NativeDebugTest < Minitest::Test
  LINE_ADVANCE = 13.872 # Helvetica at 12 pt
  MARGIN = [36.0, 36.0, 540.0, 720.0].freeze # Letter, Gamba's default margins

  def test_without_debug_the_document_is_the_same_to_the_byte_and_with_it_the_text_does_not_move
    build = ->(**options) { Gamba.document(**options) { |document| report(document) }.to_s }
    plain = build.call

    assert_equal plain, build.call(debug: false)
    assert_equal Oracle.text_layout(plain), Oracle.text_layout(build.call(debug: true))
  end

  def test_margins_boxes_and_baselines_are_drawn_over_the_page
    document = Gamba.document(debug: true) do |yielded|
      yielded.text "Alice"
      yielded.row(gap: 10) do |row|
        row.text "Bob", grow: 1
        row.text "Carol", width: 100
      end
    end
    rectangles = drawn_rectangles(document)

    second_line = 756.0 - (2 * LINE_ADVANCE)

    assert_equal [MARGIN, [36.0, 756.0 - LINE_ADVANCE, 540.0, LINE_ADVANCE], [36.0, second_line, 430.0, LINE_ADVANCE],
      [476.0, second_line, 100.0, LINE_ADVANCE], [36.0, second_line, 540.0, LINE_ADVANCE]].map { |rectangle| rectangle.map { _1.round(3) } }, rounded(rectangles).first
    first_baseline = drawn_lines(document).first.first

    assert_equal [36.0, 36.0 + document.text_width("Alice")].map { _1.round(3) }, [first_baseline[0], first_baseline[2]].map { _1.round(3) }
    assert_equal first_baseline[1], first_baseline[3]
    assert_in_delta 756 - LINE_ADVANCE, first_baseline[1], LINE_ADVANCE
  end

  def test_a_box_split_across_pages_is_outlined_on_each_down_to_the_bottom_of_its_room
    document = Gamba.document(debug: true) { |yielded| yielded.stack(padding: 10, background: "eeeeee") { |stack| 70.times { stack.text "Alice" } } }
    first_page, second_page = rounded(drawn_rectangles(document)).map { |rectangles| rectangles.drop(1).find { _1[2] == 540 } }

    assert_equal MARGIN, first_page
    assert_equal 756.0, second_page[1] + second_page[3]
  end

  def test_a_box_moved_whole_to_the_next_page_is_outlined_there_only
    document = Gamba.document(debug: true) do |yielded|
      yielded.text Array.new(50, "Alice").join("\n")
      yielded.stack(height: 300) { _1.text "Bob" }
    end
    first_page, second_page = rounded(drawn_rectangles(document))

    refute(first_page.any? { _1[3] == 300 })
    assert_includes second_page, [36.0, 456.0, 540.0, 300.0]
  end

  def test_a_transformation_left_on_the_page_moves_no_outline
    plain = Gamba.document(debug: true) { _1.text "Alice" }
    translated = Gamba.document(debug: true) do |yielded|
      yielded.text "Alice"
      yielded.prawn.translate(100, 0)
    end

    assert_empty Gamba::PdfCheck.page_differences(plain.to_s, translated.to_s)
  end

  # Its first child starts where it does: the two are told apart when either is done.
  def test_a_plain_stack_split_after_a_text_is_outlined_from_where_it_starts
    document = Gamba.document(debug: true) do |yielded|
      yielded.text "Bob"
      yielded.stack { |stack| 70.times { stack.text "Alice" } }
    end
    first_page, second_page = rounded(drawn_rectangles(document))
    stack_top = 756.0 - LINE_ADVANCE

    assert_includes first_page, [36.0, 36.0, 540.0, (stack_top - 36).round(3)]
    assert(second_page.drop(1).all? { _1[3].positive? && _1[1] + _1[3] <= 756.001 })
    assert(second_page.any? { (_1[1] + _1[3] - 756).abs < 0.001 && _1[3] > LINE_ADVANCE })
  end

  # A bordered stack draws its part on the page before the next box moves on, which is not the next box drawing.
  def test_a_gap_that_ends_a_page_leaves_no_outline_below_it
    document = Gamba.document(debug: true) do |yielded|
      yielded.stack(gap: 30, border_width: 1) do |stack|
        stack.text Array.new(51, "Alice").join("\n")
        stack.text "Bob"
      end
    end

    assert_outlines_above_the_bottom_margin(document)
  end

  # The space below a last line that just fits runs past the bottom margin: the outline stops at the margin. The
  # second document is the shape the layout fuzzer found it in, a stack kept together, with a header, higher
  # than a page.
  def test_a_text_ending_at_the_bottom_of_a_page_is_outlined_down_to_the_margin_only
    documents = [
      Gamba.document(debug: true) { |yielded| yielded.text Array.new(52, "Alice").join("\n") },
      Gamba.document(debug: true) do |yielded|
        yielded.text "Bob", size: 100
        yielded.stack(gap: 12, padding: 9, keep_together: true, header: true) do |stack|
          stack.text "Carol"
          stack.text Array.new(60, "Alice").join(" "), size: 14, width: 94
          stack.text Array.new(40, "Dan").join("\n")
        end
      end
    ]

    documents.each { assert_outlines_above_the_bottom_margin(_1) }
    assert_equal MARGIN, rounded(drawn_rectangles(documents.first)).first[1]
  end

  def test_boxes_kept_with_the_next_are_outlined_and_not_the_group_gamba_makes_of_them
    document = Gamba.document(debug: true) do |yielded|
      yielded.text "Carol", keep_with_next: true
      yielded.text "Dan"
    end

    assert_equal [MARGIN, [36.0, 756.0 - LINE_ADVANCE, 540.0, LINE_ADVANCE], [36.0, 756.0 - (2 * LINE_ADVANCE), 540.0, LINE_ADVANCE]].map { |rectangle| rectangle.map { _1.round(3) } },
      rounded(drawn_rectangles(document)).first
  end

  def test_prawn_code_turns_it_on_through_gamba_and_a_later_gamba_block_keeps_it
    prawn = Prawn::Document.new do |pdf|
      pdf.gamba(debug: true) { _1.text "Alice" }
      pdf.text "Prawn's own"
      pdf.gamba { _1.text "Bob" }
      pdf.gamba(debug: true) { _1.text "Carol" }
    end
    outlines = rounded(drawn_rectangles(prawn)).first.drop(1)

    assert_equal [756.0, 756.0 - (2 * LINE_ADVANCE), 756.0 - (3 * LINE_ADVANCE)].map { _1.round(3) }, outlines.map { (_1[1] + _1[3]).round(3) }
    assert_raises(ArgumentError) { Prawn::Document.new.gamba(debug: 1) }
  end

  def test_headers_and_footers_are_outlined_on_every_page
    document = Gamba.document(debug: true) do |yielded|
      yielded.footer { |footer, page| footer.text page.number.to_s }
      yielded.stack { |stack| 70.times { stack.text "Alice" } }
    end

    drawn_rectangles(document).each { |rectangles| assert_includes rounded([rectangles]).first, [36.0, 36.0, 540.0, LINE_ADVANCE] }
  end

  def test_the_overlay_is_drawn_once_and_as_an_artifact_of_a_tagged_document
    font = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")
    skip CORPUS_MISSING_MESSAGE unless File.exist?(font)

    document = Gamba.document(pdf: :ua, lang: "en", info: {Title: "Report"}, debug: true) do |yielded|
      yielded.register_font "DejaVu", normal: font
      yielded.style :default, font: "DejaVu"
      yielded.text "Report", role: :h1
    end
    document.to_s
    rendered_again = page_contents(document.to_s).join

    assert_equal 1, rendered_again.scan("0.6 0.6 0.6 SCN").size
    assert_match(%r{/Artifact BMC\n.*re\n.*EMC}m, rendered_again)
  end

  # The border drawn beneath the first part, as the page ends, is not the moved box drawing.
  def test_a_box_moved_whole_out_of_a_bordered_stack_is_outlined_on_the_next_page_only
    document = Gamba.document(debug: true) do |yielded|
      yielded.stack(border_width: 1, padding: 5) do |stack|
        stack.text Array.new(45, "Alice").join("\n")
        stack.stack(height: 200) { _1.text "Bob" }
      end
    end
    first_page, second_page = rounded(drawn_rectangles(document))

    assert_equal 1, first_page.count { _1[2] == 530 }, first_page.inspect
    assert(second_page.any? { _1[2] == 530 && _1[3] == 200 })
  end

  # Its top padding moves the cursor, but nothing of it is drawn before its heading goes to the next page.
  def test_a_bordered_stack_moved_whole_by_a_kept_heading_is_outlined_on_the_next_page_only
    document = Gamba.document(debug: true) do |yielded|
      yielded.text Array.new(45, "Alice").join("\n")
      yielded.stack(border_width: 1, padding: 10) do |stack|
        stack.text "Heading", keep_with_next: true
        stack.stack(height: 100) { _1.text "Bob" }
      end
    end

    assert_equal 2, drawn_rectangles(document).first.size
  end

  def test_outlines_stay_with_their_page_when_prawn_code_inserts_one_before_it
    prawn = Prawn::Document.new do |pdf|
      pdf.gamba(debug: true) { _1.text "Alice" }
      pdf.start_new_page
      pdf.gamba { _1.text "Bob", size: 40 }
      pdf.go_to_page(1)
      pdf.start_new_page
    end
    _first, inserted, last = drawn_rectangles(prawn)

    assert_equal 1, inserted.size
    assert_equal 2, last.size
  end

  def test_text_drawn_in_a_stamp_has_no_baseline
    document = Gamba.document(debug: true) do |yielded|
      yielded.prawn.repeat(:even) { yielded.prawn.text "Carol" }
      yielded.text "Alice"
    end

    assert_equal 1, drawn_lines(document).first.size
  end

  def test_a_stack_header_drawn_again_is_outlined_on_each_page
    document = Gamba.document(debug: true) do |yielded|
      yielded.stack(header: true) do |stack|
        stack.text "Header"
        stack.text Array.new(70, "Alice").join("\n")
      end
    end

    rounded(drawn_rectangles(document)).each { assert_includes _1, [36.0, (756.0 - LINE_ADVANCE).round(3), 540.0, LINE_ADVANCE] }
  end

  def test_what_is_added_after_a_render_is_outlined_at_the_next
    document = Gamba.document(debug: true) { _1.text "Alice" }
    document.to_s
    document.page_break
    document.text "Bob"
    first_page, second_page = rounded(drawn_rectangles(document))

    assert_equal 2, first_page.size
    assert_equal [MARGIN, [36.0, (756.0 - LINE_ADVANCE).round(3), 540.0, LINE_ADVANCE]], second_page
  end

  def test_debug_takes_true_or_false
    error = assert_raises(ArgumentError) { Gamba.document(debug: :yes) }

    assert_equal "debug is :yes: give true to draw the margins, the boxes and the baselines over each page", error.message
  end

  private

  def report(document)
    document.header { |header, page| header.text "Report, page #{page.number}", align: :right }
    document.text "Report", size: 20, role: :h1
    document.stack(padding: 10, border_width: 1) { |stack| 60.times { stack.text "Alice paid Bob #{_1} times." } }
    document.grid(columns: 3, gap: 5) { |grid| 6.times { grid.text "Carol #{_1}" } }
  end

  # The rectangles the overlay draws on each page, [x, y, width, height], the margins first.
  def drawn_rectangles(document)
    overlay(document) { |content| content.scan(/^(\S+) (\S+) (\S+) (\S+) re$/).map { |values| values.map(&:to_f) } }
  end

  # The lines it draws, [x1, y1, x2, y2]: the baselines.
  def drawn_lines(document)
    overlay(document) { |content| content.scan(/^(\S+) (\S+) m\n(\S+) (\S+) l$/).map { |values| values.map(&:to_f) } }
  end

  # What each page draws from the margins' grey on, which the overlay starts with.
  def overlay(document)
    page_contents(document.is_a?(Prawn::Document) ? document.render : document.to_s).map { |content| yield(content.split("0.6 0.6 0.6 SCN\n").last) }
  end

  def page_contents(pdf)
    objects = PdfObjects.new(pdf)
    objects.pages.map { objects.content(_1) }
  end

  def rounded(pages)
    pages.map { |rectangles| rectangles.map { |rectangle| rectangle.map { _1.round(3) } } }
  end

  # Every outline on every page is of positive height and above the bottom margin.
  def assert_outlines_above_the_bottom_margin(document)
    drawn_rectangles(document).each do |rectangles|
      rectangles.each { |_left, bottom, _width, height| assert(height >= 0 && bottom >= 36 - 0.001, rectangles.inspect) }
    end
  end
end
