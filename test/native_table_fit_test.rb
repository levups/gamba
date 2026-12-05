# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# A column as wide as its widest cell, its header included, no less than its min_width: the others share the rest.
class NativeTableFitTest < Minitest::Test
  ROWS = [{label: "Order", value: "2026-0042"}, {label: "Shipping address", value: "1 Example Street, Paris"}].freeze
  PADDING = [5, 5, 5, 0].freeze

  def test_a_column_of_width_fit_is_as_wide_as_its_widest_cell
    [nil, 150].each do |min_width|
      native = Gamba.document(margin: 36) do |document|
        columns = {label: {width: :fit, min_width:}.compact, value: {}}
        document.table ROWS, columns:, header: false, cell: {padding: PADDING, size: 9}
      end
      prawn = Prawn::Document.new(margin: 36) do |pdf|
        label_width = ROWS.map { pdf.width_of(_1[:label], size: 9) }.max + PADDING[1] + PADDING[3]
        label_width = [label_width, min_width].max if min_width
        data = ROWS.map { [_1[:label], _1[:value]] }
        pdf.table data, column_widths: {0 => label_width}, width: pdf.bounds.width, cell_style: {padding: PADDING, size: 9}
      end

      differences = Gamba::PdfCheck.page_differences(prawn.render, native.to_s)

      assert_empty differences, "min_width #{min_width.inspect}: the pages differ:\n#{differences.join("\n")}"
    end
  end

  def test_a_fitted_column_counts_its_header_in_its_own_weight
    document = Gamba.document(margin: 36) do |yielded|
      yielded.table ROWS, columns: {label: {title: "A much longer title", width: :fit}, value: {}}
    end

    assert_match(/\AA much longer title ?Value\z/, Gamba::PdfCheck.text_lines(document.to_s).first.first)
  end

  def test_wrong_column_widths_raise
    {
      {width: 0} => "column :label: width is 0: give a width in points, or :fit for its widest cell",
      {width: :auto} => "column :label: width is :auto: give a width in points, or :fit for its widest cell",
      {width: :fit, min_width: -1} => "column :label: min_width is -1: give a width in points, above 0",
      {width: 100, min_width: 50} => "column :label: min_width bounds a column of width: :fit, its widest cell"
    }.each do |label, message|
      error = assert_raises(ArgumentError, label.inspect) { Gamba.document { _1.table ROWS, columns: {label:, value: {}} } }

      assert_equal message, error.message, label.inspect
    end
  end
end
