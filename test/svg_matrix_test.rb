# frozen_string_literal: true

require_relative "test_helper"
require "gamba/svg"
require "matrix"

# SVG multiplies its own matrices where prawn-svg used the matrix gem: each operation against Matrix's, on random
# entries of every kind the renderers hand it, down to the class of each number, the sign of its zeros and its NaNs.
class SvgMatrixTest < Minitest::Test
  Matrix3 = Gamba::Prawn::SVG::Matrix3
  CASES = 20_000
  SPECIAL = [0, 1, -1, 2, 0.0, -0.0, 1.0, -1.0, 0.5, Float::INFINITY, -Float::INFINITY, Float::NAN, 1e-300, 1e300].freeze

  def test_products_points_and_inverses_are_matrix_s_to_the_bit
    random = Random.new(20_261_208)
    CASES.times do
      left = Array.new(9) { entry(random) }
      right = Array.new(9) { entry(random) }
      point = Array.new(3) { entry(random) }
      reference = Matrix[*left.each_slice(3)]
      ours = Matrix3.new(*left)

      assert_same_numbers (reference * Matrix[*right.each_slice(3)]).to_a.flatten, (ours * Matrix3.new(*right)).to_a.flatten, left, right
      assert_same_numbers (reference * Vector[*point]).to_a, ours.apply(*point), left, point
      expected = inverse { reference.inverse.to_a.flatten }
      actual = inverse { ours.inverse&.to_a&.flatten }
      if expected.is_a?(Exception)
        # Integer entries eliminate into Rationals, which Ruby cannot compare with NaN: both raise.
        assert_instance_of expected.class, actual, "#{actual.inspect} instead of #{expected.inspect} for #{left.inspect}"
      else
        assert_same_numbers expected, actual, left
      end
    end
  end

  def test_a_flattening_matrix_has_no_inverse
    assert_nil Matrix3.new(0.0, 0.0, 1.0, 0.0, 1.0, 2.0, 0.0, 0.0, 1.0).inverse
    assert_nil Matrix3.new(2, 4, 0, 1, 2, 0, 0, 0, 1).inverse
  end

  def test_repeated_gradients_flattened_to_a_line_paint_nothing
    gradients = <<~SVG
      <defs>
        <linearGradient id="stripes" spreadMethod="repeat" x2="0.2">
          <stop offset="0" stop-color="#4a7"/><stop offset="1" stop-color="#246"/>
        </linearGradient>
        <linearGradient id="flat" spreadMethod="reflect" gradientUnits="userSpaceOnUse" gradientTransform="scale(0)" x2="20">
          <stop offset="0" stop-color="#e33"/><stop offset="1" stop-color="#a47"/>
        </linearGradient>
      </defs>
      <line x1="5" y1="10" x2="95" y2="10" stroke="url(#stripes)" stroke-width="4"/>
      <rect x="5" y="20" width="90" height="25" fill="url(#flat)" stroke="#333"/>
    SVG
    border = %(<rect x="5" y="20" width="90" height="25" fill="none" stroke="#333"/>)

    assert_empty Gamba::PdfCheck.page_differences(svg_page(border), svg_page(gradients))
  end

  private

  def svg_page(body)
    Gamba::Prawn::Document.new { svg %(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50">#{body}</svg>), width: bounds.width }.render
  end

  # Mostly the affine matrices of transforms, gradients and patterns, with a third of their entries anything.
  def entry(random)
    case random.rand(6)
    when 0 then SPECIAL.sample(random:)
    when 1 then random.rand(-5..5)
    else ((random.rand * 400) - 200).round(random.rand(0..4))
    end
  end

  def inverse
    yield
  rescue ExceptionForMatrix::ErrNotRegular
    nil
  rescue ArgumentError => exception
    exception
  end

  def assert_same_numbers(expected, actual, *inputs)
    same = expected.nil? ? actual.nil? : actual&.size == expected.size && expected.zip(actual).all? { |want, got| same?(want, got) }
    assert same, "#{actual.inspect} instead of #{expected.inspect} for #{inputs.inspect}"
  end

  def same?(want, got)
    return false unless want.instance_of?(got.class)
    return want.nan? == got.nan? && (want.nan? || [want].pack("G") == [got].pack("G")) if want.is_a?(Float)

    want == got
  end
end
