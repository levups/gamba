# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

class SvgUseTest < Minitest::Test
  def test_use_overrides_only_the_dimensions_it_supplies
    {"" => [40, 20], 'width="80"' => [80, 20], 'height="60"' => [40, 60], 'width="auto"' => [40, 20]}.each do |attributes, (width, height)|
      actual = render(%(<defs>#{icon(40, 20)}</defs><use xlink:href="#icon" #{attributes}/>))
      expected = render(icon(width, height))

      assert_empty Gamba::PdfCheck.page_differences(expected, actual), attributes
    end
  end

  def test_auto_on_a_symbol_defaults_to_the_parent_viewport
    symbol = '<symbol id="icon" width=" auto " height="AUTO"><rect width="100%" height="100%"/></symbol>'
    actual = render(%(<defs>#{symbol}</defs><use xlink:href="#icon"/>))

    assert_empty Gamba::PdfCheck.page_differences(render('<rect width="200" height="100"/>'), actual)
  end

  private

  def icon(width, height)
    %(<svg id="icon" width="#{width}" height="#{height}" viewBox="0 0 40 20" preserveAspectRatio="none"><rect width="40" height="20"/></svg>)
  end

  def render(body)
    document = Prawn::Document.new(page_size: [200, 100], margin: 0)
    document.svg %(<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="200" height="100">#{body}</svg>)
    document.render
  end
end
