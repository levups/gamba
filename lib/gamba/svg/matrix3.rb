module Gamba
  # The 3×3 matrices of SVG transforms, gradients and patterns, written out where prawn-svg used the matrix gem. Each
  # result is computed with the same operations in the same order as Matrix, so that the numbers written into the page
  # stay the same to the last bit: sums start from the Integer 0 as Matrix's do (0 + -0.0 is 0.0), integer entries
  # stay integers, and the inverse is Matrix's Gauss-Jordan elimination, with its exact Rationals for integer entries.
  class Prawn::SVG::Matrix3
    attr_reader :a, :b, :c, :d, :e, :f, :g, :h, :i

    def self.identity
      new(1, 0, 0, 0, 1, 0, 0, 0, 1)
    end

    # The entries row by row:
    #   a b c
    #   d e f
    #   g h i
    def initialize(a, b, c, d, e, f, g, h, i) # rubocop:disable Metrics/ParameterLists
      @a = a
      @b = b
      @c = c
      @d = d
      @e = e
      @f = f
      @g = g
      @h = h
      @i = i
    end

    def *(other)
      self.class.new(
        0 + (a * other.a) + (b * other.d) + (c * other.g),
        0 + (a * other.b) + (b * other.e) + (c * other.h),
        0 + (a * other.c) + (b * other.f) + (c * other.i),
        0 + (d * other.a) + (e * other.d) + (f * other.g),
        0 + (d * other.b) + (e * other.e) + (f * other.h),
        0 + (d * other.c) + (e * other.f) + (f * other.i),
        0 + (g * other.a) + (h * other.d) + (i * other.g),
        0 + (g * other.b) + (h * other.e) + (i * other.h),
        0 + (g * other.c) + (h * other.f) + (i * other.i)
      )
    end

    # The point (x, y, z) through the matrix, as Matrix * Vector[x, y, z]: three numbers.
    def apply(x, y, z)
      [
        0 + (a * x) + (b * y) + (c * z),
        0 + (d * x) + (e * y) + (f * z),
        0 + (g * x) + (h * y) + (i * z)
      ]
    end

    def to_a
      [[a, b, c], [d, e, f], [g, h, i]]
    end

    def ==(other)
      other.is_a?(Prawn::SVG::Matrix3) && to_a == other.to_a
    end

    # The inverse, or nil when there is none, where Matrix raised ExceptionForMatrix::ErrNotRegular.
    def inverse
      source = to_a
      rows = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]

      3.times do |k|
        pivot = k
        largest = source[k][k].abs
        (k + 1).upto(2) do |j|
          value = source[j][k].abs
          if value > largest
            pivot = j
            largest = value
          end
        end
        return nil if largest.zero?

        if pivot != k
          source[pivot], source[k] = source[k], source[pivot]
          rows[pivot], rows[k] = rows[k], rows[pivot]
        end
        diagonal = source[k][k]

        3.times do |other|
          next if other == k

          quotient = source[other][k].quo(diagonal)
          source[other][k] = 0
          (k + 1).upto(2) { |j| source[other][j] -= source[k][j] * quotient }
          3.times { |j| rows[other][j] -= rows[k][j] * quotient }
        end

        (k + 1).upto(2) { |j| source[k][j] = source[k][j].quo(diagonal) }
        3.times { |j| rows[k][j] = rows[k][j].quo(diagonal) }
      end

      self.class.new(*rows[0], *rows[1], *rows[2])
    end
  end
end
