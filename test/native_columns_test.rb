# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# Paragraphs spread in order over columns as even as can be, each paragraph whole: legal notes under an invoice.
class NativeColumnsTest < Minitest::Test
  LINE_COUNTS = [3, 1, 4, 1, 5, 9, 2, 6].freeze
  CHILD_GAP = 6
  COLUMN_GAP = 20

  def test_children_are_cut_in_order_into_the_columns_whose_tallest_is_shortest
    [1, 2, 3, 8, 10].each do |count|
      columns = Gamba.document(margin: 36) do |document|
        document.columns(count:, gap: [CHILD_GAP, COLUMN_GAP]) { |column| paragraphs.each { column.text _1 } }
        document.text "Below"
      end
      expected = Gamba.document(margin: 36) do |document|
        document.row(gap: COLUMN_GAP) do |row|
          best_split(count).each { |children| row.stack(gap: CHILD_GAP) { |stack| children.each { stack.text _1 } } }
          (count - best_split(count).size).times { row.stack { nil } }
        end
        document.text "Below"
      end

      differences = Gamba::PdfCheck.page_differences(expected.to_s, columns.to_s)

      assert_empty differences, "#{count} columns: the pages differ:\n#{differences.join("\n")}"
    end
  end

  def test_columns_move_whole_to_the_next_page
    document = Gamba.document(margin: 36) do |yielded|
      yielded.text "Above\n" * 45
      yielded.columns(count: 2) { |column| paragraphs.each { column.text _1 } }
    end

    texts = Gamba::PdfCheck.text_lines(document.to_s)

    assert_equal 2, texts.size
    assert_includes texts.last.join(" "), "line 1 of 1"
  end

  def test_wrong_counts_gaps_and_children_raise
    {
      -> { _1.columns(count: 0) { nil } } => "count is 0: give the number of columns, 1 or more",
      -> { _1.columns(count: 2, gap: [1, 2, 3]) { nil } } => "gap is [1, 2, 3]: give one number, or [between children, between columns]",
      -> { _1.columns(count: 2) { |column| column.text "Alice", width: 50 } } => "width and grow mean nothing in columns: they share its width equally"
    }.each do |build, message|
      error = assert_raises(ArgumentError) { Gamba.document(&build) }

      assert_equal message, error.message
    end
  end

  private

  def paragraphs
    LINE_COUNTS.each_with_index.map { |lines, index| Array.new(lines) { "Paragraph #{index + 1}, line #{_1 + 1} of #{lines}" }.join("\n") }
  end

  # Brute force over every way to cut the paragraphs in order: each line is as high, so line counts compare heights.
  def best_split(count)
    count = [count, LINE_COUNTS.size].min
    line_height = Prawn::Document.new.font.height
    splits = (1...LINE_COUNTS.size).to_a.combination(count - 1).map do |cuts|
      [0, *cuts, LINE_COUNTS.size].each_cons(2).map { |first, last| (first...last).to_a }
    end
    best = splits.min_by do |split|
      split.map { |indexes| (indexes.sum { LINE_COUNTS[_1] } * line_height) + (CHILD_GAP * (indexes.size - 1)) }.max
    end
    best.map { |indexes| indexes.map { paragraphs[_1] } }
  end
end
