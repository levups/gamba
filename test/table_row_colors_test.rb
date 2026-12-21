# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

class TableRowColorsTest < Minitest::Test
  def test_stripes_start_after_all_header_rows_on_every_page
    document = Prawn::Document.new(page_size: [200, 125], margin: 0)
    colors = []
    document.table([["Report"], ["Name"], ["Alice"], ["Bob"], ["Carol"]], header: 2,
      cell_style: {height: 28}, row_colors: %w[EEEEEE CCCCCC]) do |table|
      table.before_rendering_page { |cells| colors << cells.map(&:background_color) }
    end

    assert_equal [[nil, nil, "EEEEEE", "CCCCCC"], [nil, nil, "EEEEEE"]], colors
  end
end
