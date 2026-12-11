# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "gamba/prawn"

# Stacks and rows of Gamba's own API: boxes measured, then placed, with pages broken between a stack's children.
class NativeLayoutTest < Minitest::Test
  PARAGRAPHS = Array.new(30) { |index| "Paragraph #{index} #{"word " * 60}".strip }

  def test_a_stack_of_texts_without_widow_or_orphan_rules_draws_what_prawn_text_calls_draw_across_pages
    native = Gamba.document { |document| document.stack { |stack| PARAGRAPHS.each { |paragraph| stack.text paragraph, size: 10, widows: 1, orphans: 1 } } }
    prawn = Prawn::Document.new { PARAGRAPHS.each { |paragraph| text paragraph, size: 10 } }

    assert_operator native.prawn.page_count, :>, 1
    assert_equal pages(prawn.render), pages(native.to_s)
    assert_in_delta prawn.cursor, native.prawn.cursor, 0.001
  end

  def test_a_stack_separates_its_children_by_its_gap_and_insets_them_by_its_padding
    y_after = nil
    document = Gamba.document(margin: 50) do |yielded|
      yielded.stack(gap: 10, padding: [5, 20]) do |stack|
        stack.text "A"
        stack.text "B"
      end
      y_after = yielded.prawn.y
    end
    first, second = glyphs(document.to_s)
    line_advance = Prawn::Document.new.height_of("A")

    assert_in_delta 70, first[3], 0.01
    assert_in_delta line_advance + 10, second[4] - first[4], 0.01
    assert_in_delta 792 - 50 - 5 - (2 * line_advance) - 10 - 5, y_after, 0.01
  end

  def test_a_row_gives_children_their_width_and_shares_the_rest_by_grow
    document = Gamba.document(margin: 50, page_size: [600, 400]) do |yielded|
      yielded.row(gap: 10) do |row|
        row.text "A", width: 100
        row.text "B"
        row.text "C", grow: 2
      end
    end

    assert_equal [50.0, 160.0, 296.67], glyphs(document.to_s).map { _1[3] }
  end

  def test_a_row_is_as_high_as_its_tallest_child
    document = Gamba.document do |yielded|
      yielded.row do |row|
        row.text "short"
        row.stack { |stack| 4.times { stack.text "line" } }
      end
      yielded.text "after"
    end
    after = glyphs(document.to_s).select { _1.first == "a" }.last
    first_line = glyphs(document.to_s).first

    assert_in_delta 4 * Prawn::Document.new.height_of("line"), after[4] - first_line[4], 0.01
  end

  def test_a_stack_kept_together_moves_whole_to_the_next_page
    kept, split = [true, false].map do |keep_together|
      Gamba.document do |document|
        document.prawn.move_down 660
        document.stack(keep_together:) { |stack| 6.times { |index| stack.text "line #{index}" } }
      end
    end

    assert_equal [0, 6], lines_by_page(kept.to_s)
    assert_equal [4, 2], lines_by_page(split.to_s)
  end

  def test_a_row_moves_whole_to_the_next_page
    document = Gamba.document do |yielded|
      yielded.prawn.move_down 700
      yielded.row { |row| 2.times { row.text "word " * 30 } }
    end

    assert_equal [0, 4], lines_by_page(document.to_s)
  end

  def test_the_gap_is_dropped_at_the_top_of_a_page
    document = Gamba.document(margin: 50) do |yielded|
      yielded.prawn.move_down 680
      yielded.stack(gap: 40) { |stack| 2.times { stack.text "line" } }
    end
    first_page, second_page = pages(document.to_s)
    top_of_a_page = pages(Gamba.document(margin: 50) { |yielded| yielded.text "line" }.to_s).first.first[4]

    assert_equal 4, first_page.size
    assert_in_delta top_of_a_page, second_page.first[4], 0.01
  end

  def test_a_background_and_a_border_are_drawn_around_the_whole_box
    plain = Gamba.document { |document| document.stack(padding: 10) { |stack| stack.text "A" } }
    decorated = Gamba.document { |document| document.stack(padding: 10, background: "eeeeee", border_color: "ff0000", border_width: 2) { |stack| stack.text "A" } }
    rectangle = /^36\.0 722\.128 540\.0 33\.872 re$/

    assert_equal 0, uncompressed(plain.to_s).scan(rectangle).size
    assert_equal 2, uncompressed(decorated.to_s).scan(rectangle).size
    assert_equal glyphs(plain.to_s), glyphs(decorated.to_s)
  end

  def test_a_decorated_stack_splits_across_pages_drawn_around_each_part_with_its_padding
    document = Gamba.document do |yielded|
      yielded.prawn.move_down 640
      yielded.stack(padding: 10, background: "eeeeee", border_color: "ff0000") do |stack|
        stack.text "line 0", color: "0000ff"
        5.times { |index| stack.text "line #{index + 1}" }
      end
    end
    first_page, second_page = pages(document.to_s)
    contents = page_contents(document.to_s)

    assert_equal [4, 2], lines_by_page(document.to_s)
    # Each part reaches the page's margin where the stack is cut, and keeps the padding clear on either side.
    assert_equal 2, contents[0].scan(/^36\.0 36\.0 540\.0 80\.0 re$/).size
    assert_equal 2, contents[1].scan(/^36\.0 708\.256 540\.0 47\.744 re$/).size
    assert_operator 792 - first_page.last[4] - 36, :>=, 10
    assert_in_delta second_page.first[4], 36 + 10 + Prawn::Document.new.font.ascender, 0.01
    # Each part is drawn under the text, in the colour space of the page where it starts.
    contents.each { |content| assert_operator content.index(" re\n"), :<, content.index("BT") }
    assert_nil with_file(document.to_s) { |path| Oracle.invalidity(path) }
  end

  def test_a_decorated_stack_kept_together_moves_whole_to_the_next_page
    document = Gamba.document do |yielded|
      yielded.prawn.move_down 660
      yielded.stack(background: "eeeeee", keep_together: true) { |stack| 6.times { |index| stack.text "line #{index}" } }
    end

    assert_equal [0, 6], lines_by_page(document.to_s)
  end

  def test_a_stack_kept_together_higher_than_a_page_opens_the_next_one_and_breaks_there
    document = Gamba.document do |yielded|
      yielded.text "before"
      yielded.stack(keep_together: true) { |stack| 60.times { |index| stack.text "line #{index}" } }
    end
    first_page, second_page, third_page = pages(document.to_s)

    assert_equal %w[before], lines(first_page)
    assert_equal "line 0", lines(second_page).first
    assert_equal "line 59", lines(third_page).last
  end

  def test_a_stack_kept_together_higher_than_a_page_starts_at_the_top_of_one_without_leaving_it_empty
    [0, 20].each do |padding|
      document = Gamba.document do |yielded|
        yielded.stack(padding:) { |outer| outer.stack(keep_together: true) { |stack| 60.times { |index| stack.text "line #{index}" } } }
      end

      assert_equal "line 0", lines(pages(document.to_s).first).first, "padding #{padding}"
    end
  end

  # Its top padding and a first child that fits a page but not below that padding would leave the new page empty:
  # the stack starts where it is, and the child moves to the next page on its own.
  def test_a_stack_kept_together_higher_than_a_page_does_not_open_one_its_start_would_leave_empty
    document = Gamba.document do |yielded|
      yielded.text "before"
      yielded.stack(keep_together: true, padding: 30) do |outer|
        outer.stack(keep_together: true) { |inner| 50.times { |index| inner.text "inner #{index}" } }
        10.times { |index| outer.text "line #{index}" }
      end
    end
    first_page, second_page = pages(document.to_s)

    assert_equal %w[before], lines(first_page)
    assert_equal "inner 0", lines(second_page).first
  end

  # A chat transcript: each message a bubble kept whole, indented by a plain stack's padding. One higher than a
  # page is cut into parts, each with its background and its padding.
  def test_a_bubble_higher_than_a_page_breaks_with_its_background_drawn_around_each_part
    document = Gamba.document do |yielded|
      yielded.stack(gap: 10) do |thread|
        [2, 70, 2].each_with_index do |count, message|
          thread.stack(keep_together: true) do |entry|
            entry.stack(padding: [0, 0, 0, 160]) do |indent|
              indent.stack(padding: 8, gap: 4, background: "eeeeee", radius: 6) do |bubble|
                count.times { |index| bubble.text "message #{message} line #{index}" }
              end
            end
          end
        end
      end
    end
    pdf = document.to_s
    first_page, second_page = pages(pdf)

    assert_equal ["message 0 line 0", "message 0 line 1"], lines(first_page)
    assert_equal "message 1 line 0", lines(second_page).first
    # One rounded background per part: message 0 on page 1, message 1 on pages 2 and 3, message 2 on page 3.
    assert_equal [1, 1, 2], page_contents(pdf).map { _1.scan(/^h\nf$/).size }
    assert_nil with_file(pdf) { |path| Oracle.invalidity(path) }
  end

  def test_a_stack_kept_together_inside_one_higher_than_a_page_still_moves_whole
    document = Gamba.document do |yielded|
      yielded.stack(keep_together: true) do |outer|
        48.times { |index| outer.text "line #{index}" }
        outer.stack(keep_together: true) { |inner| 6.times { |index| inner.text "kept #{index}" } }
        20.times { |index| outer.text "after #{index}" }
      end
    end
    first_page, second_page = pages(document.to_s)

    assert_equal "line 47", lines(first_page).last
    assert_equal ["kept 0", "kept 5"], lines(second_page).values_at(0, 5)
  end

  # The stack starts right below what is kept with it, which goes to the next page with its first lines when this
  # one is too short for them: a heading is never left alone.
  def test_a_heading_kept_with_a_stack_higher_than_a_page_stays_above_it
    tall = ->(box, **options) { box.stack(keep_together: true, **options) { |stack| 55.times { |index| stack.text "line #{index}" } } }
    sections = {
      "kept" => ->(document) { tall.call(document) },
      "kept with a caption" => ->(document) { tall.call(document, keep_with_next: true) && document.text("Caption") },
      "decorated" => ->(document) { tall.call(document, padding: 30, background: "eeeeee") },
      "in a decorated stack" => ->(document) { document.stack(padding: 30, background: "eeeeee") { |section| tall.call(section) } }
    }
    sections.each do |name, section|
      [0, 632, 670, 690].each do |room_taken|
        document = Gamba.document do |yielded|
          yielded.text "before"
          yielded.prawn.move_down room_taken
          yielded.text "Heading", keep_with_next: true
          section.call(yielded)
        end
        all_lines = pages(document.to_s).map { lines(_1) }
        heading_page = all_lines.find { _1.include?("Heading") }

        assert_equal "line 0", heading_page[heading_page.index("Heading") + 1], "#{name}, #{room_taken} pt taken"
        assert all_lines.none?(&:empty?), "#{name}, #{room_taken} pt taken: an empty page"
      end
    end
  end

  def test_a_stack_given_a_height_higher_than_a_page_still_raises
    [{}, {keep_together: true}].each do |options|
      error = assert_raises(Prawn::Errors::CannotFit) do
        Gamba.document { |document| document.stack(height: 1000, **options) { |stack| stack.text "line" } }
      end

      assert_equal "page 1: a stack given a height is 1000.0 pt high, the page has 720.0 pt: it cannot be split", error.message
    end
  end

  # Found by the layout fuzzer: the gap below a last line, or the bottom padding of a plain stack inside, reached
  # past the page and took the frame with it. Three lines of 13.872 pt leave 1.5 pt of the last one's gap past the
  # page, and a padding of 30 pt runs past it.
  def test_a_decorated_stack_ending_at_the_bottom_of_a_page_stays_within_its_margins
    [0, 30].each do |inner_padding|
      document = Gamba.document(page_size: [400, 300], margin: 45) do |yielded|
        yielded.prawn.move_down 210 - ((3 * 13.872) - 1.5)
        yielded.stack(border_width: 1) do |frame|
          2.times { frame.text "word" }
          frame.stack(padding: [0, 0, inner_padding, 0]) { |inner| inner.text "word" }
        end
      end
      bottoms = page_contents(document.to_s).flat_map { _1.scan(/^[\d.]+ ([\d.]+) [\d.]+ [\d.]+ re$/).flatten }

      assert_equal 1, bottoms.size
      assert_in_delta 45, Float(bottoms.first), 0.001, "inner padding #{inner_padding}"
    end
  end

  def test_nested_decorated_stacks_and_tables_split_inside_a_decorated_stack
    document = Gamba.document do |yielded|
      yielded.stack(padding: 12, border_color: "ff0000") do |outer|
        outer.stack(padding: 6, background: "ccddff") { |inner| 30.times { |index| inner.text "inner #{index}" } }
        outer.table(Array.new(60) { |index| {name: "row #{index}"} })
      end
    end
    pages = pages(document.to_s)

    assert_equal 3, pages.size
    pages.each do |glyphs|
      # Positions from the top: no line enters the outer stack's padding at either end of a page.
      assert_operator glyphs.map(&:last).max, :<=, 792 - 36 - 12
      assert_operator glyphs.map(&:last).min, :>=, 36 + 12
    end
    assert_nil with_file(document.to_s) { |path| Oracle.invalidity(path) }
  end

  def test_a_box_that_cannot_be_split_and_is_higher_than_a_page_raises
    error = assert_raises(Prawn::Errors::CannotFit) do
      Gamba.document { |document| document.row { |row| row.text "word " * 5000 } }
    end

    assert_match(/\Apage 1: a row is [\d.]+ pt high, the page has 720\.0 pt: it cannot be split\z/, error.message)
  end

  def test_children_wider_than_their_row_raise
    error = assert_raises(Prawn::Errors::CannotFit) do
      Gamba.document { |document| document.row(gap: 10) { |row| 2.times { row.text "A", width: 300 } } }
    end

    assert_equal "a row's children are 70.0 pt wider than the row: their widths and gaps take 610.0 pt of its 540.0 pt", error.message
  end

  def test_a_box_that_does_not_fit_is_named_with_its_style_its_role_and_its_page
    error = assert_raises(Prawn::Errors::CannotFit) do
      Gamba.document do |document|
        document.style(:poster, size: 800)
        document.text "Alice"
        document.page_break
        document.text "i", style: :poster, role: :h1
      end
    end

    assert_match(/\Apage 2: the text "i" \(style :poster, role :h1\) has a line [\d.]+ pt high, the page has 720\.0 pt\z/, error.message)
    role = assert_raises(Prawn::Errors::CannotFit) do
      Gamba.document { |document| document.stack(height: 10, role: :figure, alt: "Bob") { |stack| stack.text "Alice\nBob" } }
    end

    assert_match(/\Aa stack given a height \(role :figure\) holds [\d.]+ pt more than its 10 pt let in\z/, role.message)
  end

  def test_a_mistyped_value_names_the_closest_accepted_one
    document = Gamba.document

    assert_equal "align is :centre (did you mean :center?): accepted alignments are :left, :center, :right, :justify", assert_raises(ArgumentError) { document.text "Alice", align: :centre }.message
    assert_match(/\Avalign is :botom \(did you mean :bottom\?\): /, assert_raises(ArgumentError) { document.stack(valign: :botom) { nil } }.message)
    assert_match(/\Aweight is :blod \(did you mean :bold\?\): /, assert_raises(ArgumentError) { document.text "Alice", weight: :blod }.message)
    assert_match(/\Arole is :figur \(did you mean :figure\?\): /, assert_raises(ArgumentError) { document.image "alice.png", role: :figur }.message)
    assert_match(/\Aoverflow is :shrink_to_fix \(did you mean :shrink_to_fit\?\): /, assert_raises(ArgumentError) { document.text "Alice", overflow: :shrink_to_fix }.message)
    assert_equal "align is :middle: accepted alignments are :left, :center, :right", assert_raises(ArgumentError) { document.qr_code "alice", align: :middle }.message
    colour = 'give an RGB hex such as "1a2b3c", [c, m, y, k] or a spot colour'
    assert_equal %(color is "#ff0000" (did you mean "ff0000"?): #{colour}), assert_raises(ArgumentError) { document.text "Alice", color: "#ff0000" }.message
    assert_equal %(color is "blue": #{colour}), assert_raises(ArgumentError) { document.text ["Alice", {text: "Bob", color: "blue"}] }.message
    assert_equal %(background is "#eeeeee" (did you mean "eeeeee"?): #{colour}), assert_raises(ArgumentError) { document.stack(background: "#eeeeee") { nil } }.message
    assert_equal %(color is [255, 0, 0]: #{colour}), assert_raises(ArgumentError) { document.text "Alice", color: [255, 0, 0] }.message
    assert_equal %(color is "red": #{colour}), assert_raises(ArgumentError) { document.table([{name: "alice"}], columns: {name: {color: "red"}}) }.message
    assert_equal %(background is "#eeeeee" (did you mean "eeeeee"?): #{colour}), assert_raises(ArgumentError) { document.table([{name: "alice"}], header: {background: "#eeeeee"}) }.message
    assert_match(/\Aalign is :centre \(did you mean :center\?\)/, assert_raises(ArgumentError) { document.table([{name: "alice"}], columns: {name: {align: :centre}}) }.message)
    assert_equal %(color is "#000000" (did you mean "000000"?): #{colour}), assert_raises(ArgumentError) { document.qr_code "alice", color: "#000000" }.message
    assert_equal %(color is "black": #{colour}), assert_raises(ArgumentError) { document.barcode "ALICE", type: :code128, color: "black" }.message
  end

  def test_the_right_value_in_the_wrong_type_names_its_accepted_form
    document = Gamba.document

    assert_match(/\Aalign is "center" \(did you mean :center\?\): /, assert_raises(ArgumentError) { document.text "Alice", align: "center" }.message)
    assert_match(/\Ahyphenate is :fr \(did you mean "fr"\?\): /, assert_raises(ArgumentError) { document.text "Alice", hyphenate: :fr }.message)
  end

  def test_false_means_no_colour_as_before
    document = Gamba.document do |yielded|
      yielded.stack(background: false, border_color: nil) { |stack| stack.text ["Alice", {text: "Bob", color: false}] }
      yielded.text "Carol", color: [0, 100, 100, 0]
    end

    assert_match(/%PDF/, document.to_s)
  end

  def test_what_prawn_raises_about_a_box_names_the_box
    wide = assert_raises(Prawn::Errors::CannotFit) { Gamba.document { _1.text "W", size: 900 } }
    glyph = assert_raises(Prawn::Errors::IncompatibleStringEncoding) { Gamba.document { _1.text "Ελλάδα" } }
    image = assert_raises(Prawn::Errors::UnsupportedImageType) { Gamba.document { _1.image StringIO.new("alice"), role: :artifact } }
    table = assert_raises(Prawn::Errors::CannotFit) { Gamba.document { _1.table([{name: "alice"}], columns: {name: {width: 900}}) } }

    assert_equal 'the text "W" has a glyph wider than its box', wide.message
    assert_match(/\Athe text "Ελλάδα": "Ε" \(U\+0395\) is in none of the fonts tried: /, glyph.message)
    assert_equal "an image (role :artifact): image file is an unrecognised format", image.message
    assert_equal "a table needs at least 900.0 pt, its box has 540.0 pt: :name takes 900.0 pt (its width); it narrows with a smaller width for :name", table.message
  end

  def test_errors_name_a_box_whatever_its_content
    mixed = assert_raises(Prawn::Errors::IncompatibleStringEncoding) { Gamba.document { _1.text ["Ελλάδα", "caf\xC3\xA9".b] } }
    header = assert_raises(Prawn::Errors::CannotFit) do
      Gamba.document(page_size: [200, 100]) { |document| document.table([], columns: {name: {title: "alice " * 80}}) }
    end
    bytes = assert_raises(ArgumentError) { Gamba.document { _1.image "\x89PNG\r\n\x1A\n\0\0alice".b } }
    jpeg = assert_raises(Prawn::Images::JPG::FormatError) { Gamba.document { _1.image StringIO.new("\xFF\xD8\xFF\x00".b) } }
    missing = assert_raises(ArgumentError) { Gamba.document { _1.image "missing.png" } }
    pdf = assert_raises(Prawn::Errors::MalformedPDF) { Gamba.document { _1.pdf_page StringIO.new("%PDF-1.4 alice") } }
    cell_glyph = assert_raises(Prawn::Errors::CannotFit) { Gamba.document { _1.table([{name: "W"}], columns: {name: {width: 10, size: 40}}) } }
    cell_encoding = assert_raises(Prawn::Errors::IncompatibleStringEncoding) { Gamba.document { _1.table([{name: "Ελλάδα"}]) } }

    assert_match(/\Athe text "Ελλάδαcaf��": /, mixed.message)
    assert_match(/\Aa table: its header is [\d.]+ pt high, the page has 28\.0 pt\z/, header.message)
    assert_equal "an image (15 bytes) is not a path: give the image's path, or its bytes in an IO such as StringIO.new(bytes)", bytes.message
    assert_nil jpeg.cause
    assert_equal "an image: Truncated JPEG", jpeg.message
    assert_equal "the image missing.png is not found", missing.message
    assert_equal "the image logo is not found", assert_raises(ArgumentError) { Gamba.document { _1.image "logo" } }.message
    assert_equal "", Gamba::Suggestion.for("Helvetic\xFF", %w[Helvetica])
    assert_match(/\Aa PDF page: /, pdf.message)
    assert_equal "a table has a glyph wider than its cell", cell_glyph.message
    assert_match(/\Aa table: "Ε" \(U\+0395\) is in none of the fonts tried: /, cell_encoding.message)
  end

  def test_errors_name_what_holds_the_refused_value
    colour = 'give an RGB hex such as "1a2b3c", [c, m, y, k] or a spot colour'
    binary = assert_raises(ArgumentError) { Gamba.document { _1.image "\xFF\xD8\xFF\xE0alice".b } }
    stripes = assert_raises(ArgumentError) { Gamba.document { _1.table([{name: "alice"}], stripes: ["ffffff", "#eeeeee"]) } }
    border = assert_raises(ArgumentError) { Gamba.document { _1.table([{name: "alice"}], cell: {border_color: ["ff0000", "green"]}) } }
    no_border = assert_raises(ArgumentError) { Gamba.document { _1.table([{name: "alice"}], cell: {border_color: false}) } }
    default = assert_raises(ArgumentError) { Gamba.document { |document| document.style(:default, color: "#333333").table([{name: "alice"}]) } }
    named = assert_raises(ArgumentError) { Gamba.document { |document| document.style(:title, align: :centre).text "Alice", style: :title } }

    assert_equal "an image (9 bytes) is not a path: give the image's path, or its bytes in an IO such as StringIO.new(bytes)", binary.message
    assert_equal %(stripes is "#eeeeee" (did you mean "eeeeee"?): #{colour}), stripes.message
    assert_equal %(border_color is "green": #{colour}), border.message
    assert_equal "border_color is false: give a colour, or borders: [] for cells without borders", no_border.message
    assert_equal %(style :default: color is "#333333" (did you mean "333333"?): #{colour}), default.message
    assert_equal "style :title: align is :centre (did you mean :center?): accepted alignments are :left, :center, :right, :justify", named.message
    Gamba.document { _1.table([{name: "alice"}], stripes: %w[ffffff eeeeee], cell: {border_color: %w[ff0000 00ff00 0000ff]}) }.to_s
  end

  def test_a_code_without_a_colour_is_drawn_black
    document = Gamba.document do |yielded|
      yielded.qr_code "alice", color: nil
      yielded.data_matrix "alice", color: false
      yielded.barcode "ALICE", type: :code128, color: nil
    end

    assert_equal ["0.0 0.0 0.0 scn"] * 3, page_contents(document.to_s).first.scan(/^.* scn$/)
  end

  # Only what fails where the cursor is names a page: a box measured before it is placed may end up on another one.
  def test_a_box_measured_before_it_is_placed_names_no_page
    error = assert_raises(Prawn::Errors::CannotFit) do
      Gamba.document do |document|
        document.text "Alice"
        document.page_break
        document.stack(keep_together: true) { |stack| stack.stack(height: 10) { |inner| inner.text "Alice\nBob" } }
      end
    end

    assert_match(/\Aa stack given a height holds [\d.]+ pt more than its 10 pt let in\z/, error.message)
  end

  def test_what_a_page_hook_raises_is_not_blamed_on_the_text
    error = assert_raises(Prawn::Errors::CannotFit) do
      Gamba.document do |document|
        document.prawn.on_page_create { raise Prawn::Errors::CannotFit, "the page hook" }
        document.text "Alice " * 2000
      end
    end

    assert_equal "the page hook", error.message
  end

  def test_a_name_matching_itself_suggests_nothing_in_prawns_api
    error = assert_raises(Prawn::Errors::UnknownFont) do
      Prawn::Document.new do
        font_families.update("Alice" => {normal: "#{Prawn::DATADIR}/fonts/DejaVuSans.ttf"})
        font("Alice", style: :bold)
      end
    end

    assert_equal "Alice (bold) is not a known font.", error.message
  end

  def test_unknown_or_contradictory_options_raise
    document = Gamba.document

    assert_match(/\Aunknown option :gab \(did you mean :gap\?\): accepted options are :width, :grow, :keep_with_next, :role, :alt, :lang, :height, :min_height, :valign, :gap, /, assert_raises(ArgumentError) { document.stack(gab: 2) { nil } }.message)
    assert_raises(ArgumentError) { document.row(keep_together: true) { nil } }
    assert_raises(ArgumentError) { document.stack(padding: [1, 2, 3]) { nil } }
    assert_raises(ArgumentError) { document.row { |row| row.text "A", width: 10, grow: 1 } }
    assert_raises(ArgumentError) { document.stack { |stack| stack.text "A", grow: 1 } }
    assert_raises(ArgumentError) { document.stack { |stack| stack.text "A", colour: "ff0000" } }
    assert_raises(ArgumentError) { document.stack { |stack| stack.text "A", style: :missing } }
  end

  def test_styles_apply_inside_boxes
    document = Gamba.document do |yielded|
      yielded.style :default, font: "Courier", size: 10
      yielded.style :title, size: 18, weight: :bold
      yielded.row do |row|
        row.text "A", style: :title
        row.stack { |stack| stack.text "B", italic: true }
      end
    end

    assert_equal [["A", "Courier-Bold", 18.0], ["B", "Courier-Oblique", 10.0]], glyphs(document.to_s).map { _1.first(3) }
  end

  def test_a_component_drawn_in_a_box_receives_the_box
    address = ->(builder) { builder.text "1 Example Street" }
    document = Gamba.document do |yielded|
      yielded.row do |row|
        row.text "Alice"
        row.draw address
      end
    end

    assert_equal 2, glyphs(document.to_s).map { _1[3] }.uniq.count { |x| [36.0, 306.0].include?(x) }
    assert_equal 1, lines_by_page(document.to_s).first
  end

  def test_a_box_in_prawn_code_starts_at_the_cursor_within_the_bounds_and_leaves_the_cursor_below
    cursor_after = nil
    pdf = Prawn::Document.new do
      text "Before"
      bounding_box([100, cursor], width: 200) do
        gamba { |document| document.row { |row| 2.times { row.text "cell" } } }
      end
      cursor_after = cursor
      text "After"
    end
    before, *cells, after = glyphs(pdf.render).select { ["B", "c", "A"].include?(_1.first) }
    line_advance = pdf.height_of("cell")

    assert_equal [136.0, 236.0], cells.map { _1[3] }
    assert_in_delta 720 - (2 * line_advance), cursor_after, 0.01
    assert_in_delta 2 * line_advance, after[4] - before[4], 0.01
  end

  def test_a_laid_out_document_is_a_valid_pdf_rendered_the_same_twice
    render = lambda do
      Gamba.document do |document|
        document.row(gap: 12, padding: 8, background: "eeeeee", border_color: "999999") do |row|
          row.stack(gap: 4) { |stack| PARAGRAPHS.first(3).each { |paragraph| stack.text paragraph } }
          row.text "Due 2026-12-01", width: 120, align: :right
        end
        document.stack(gap: 6) { |stack| PARAGRAPHS.each { |paragraph| stack.text paragraph } }
      end.to_s
    end
    pdf = render.call

    assert_equal pdf, render.call
    Tempfile.create(["layout", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.flush

      assert_nil Oracle.invalidity(file.path)
    end
  end

  private

  def lines_by_page(pdf)
    pages(pdf).map { |page| page.map(&:last).uniq.size }
  end

  def lines(page)
    page.chunk_while { |glyph, following| glyph.last == following.last }.map { |line| line.map(&:first).join }
  end

  def glyphs(pdf)
    pages(pdf).flatten(1)
  end

  def pages(pdf)
    with_file(pdf) { |path| Oracle.text_layout(path).map(&:glyphs) }
  end

  def page_contents(pdf)
    uncompressed(pdf).split("%% Contents for page ").drop(1)
  end

  def uncompressed(pdf)
    with_file(pdf) { |path| Open3.capture2("qpdf", "--qdf", "--object-streams=disable", path, "-").first.b }
  end

  def with_file(pdf)
    Tempfile.create(["layout", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.flush
      yield file.path
    end
  end
end
