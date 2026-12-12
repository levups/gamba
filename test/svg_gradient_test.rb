# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"

# userSpaceOnUse gradients that leave coordinates out take SVG 1.1's defaults (§13.2.2, §13.2.3), resolved against the
# viewport, where prawn-svg left them nil.
class SvgGradientTest < Minitest::Test
  def test_a_linear_gradient_defaults_its_missing_coordinates
    gradient = gradient(%(<linearGradient id="g" gradientUnits="userSpaceOnUse" y2="100">#{STOP}</linearGradient>))

    assert_equal [0.0, 0.0, 200.0, 100.0], [gradient.x1, gradient.y1, gradient.x2, gradient.y2]
  end

  def test_a_radial_gradient_defaults_its_centre_and_focus_to_the_viewport_centre
    gradient = gradient(%(<radialGradient id="g" gradientUnits="userSpaceOnUse" r="40">#{STOP}</radialGradient>))

    assert_equal [100.0, 50.0, 40.0, 100.0, 50.0, 0.0], [gradient.cx, gradient.cy, gradient.r, gradient.fx, gradient.fy, gradient.fr]
  end

  def test_a_radial_gradient_focus_defaults_to_its_given_centre
    gradient = gradient(%(<radialGradient id="g" gradientUnits="userSpaceOnUse" cx="30" cy="20">#{STOP}</radialGradient>))

    assert_equal [30.0, 20.0], [gradient.fx, gradient.fy]
  end

  def test_an_inherited_coordinate_wins_over_the_default
    gradient = gradient(<<~SVG)
      <linearGradient id="parent" x2="50" y1="10">#{STOP}</linearGradient>
      <linearGradient id="g" gradientUnits="userSpaceOnUse" xlink:href="#parent"/>
    SVG

    assert_equal [0.0, 10.0, 50.0, 0.0], [gradient.x1, gradient.y1, gradient.x2, gradient.y2]
  end

  private

  STOP = %(<stop offset="0" stop-color="#4a7"/><stop offset="1" stop-color="#e33"/>)

  def gradient(definitions)
    data = %(<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 200 100"><defs>#{definitions}</defs></svg>)
    Prawn::SVG::Document.new(data, [200, 100], {}).gradients["g"]
  end
end
