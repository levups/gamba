# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"
require "open3"
require "tempfile"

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
    rendered_again = uncompressed(document.to_s)

    assert_equal 1, rendered_again.scan("0.6 0.6 0.6 SCN").size
    assert_match(%r{/Artifact BMC\n.*re\n.*EMC}m, rendered_again)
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
    pages = uncompressed(document.to_s).split(/^%% Contents for page \d+$/).drop(1)
    pages.map { |page| yield(page[/stream\n(.*?)endstream/m, 1].split("0.6 0.6 0.6 SCN\n").last) }
  end

  def rounded(pages)
    pages.map { |rectangles| rectangles.map { |rectangle| rectangle.map { _1.round(3) } } }
  end

  def uncompressed(pdf)
    Tempfile.create(["debug", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.close
      Open3.capture2("qpdf", "--qdf", "--object-streams=disable", file.path, "-").first.b
    end
  end
end
