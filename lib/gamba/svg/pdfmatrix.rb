module Gamba
  module Prawn::SVG::PDFMatrix
    def load_matrix(matrix)
      if matrix.is_a?(Prawn::SVG::Matrix3)
        matrix
      elsif matrix.is_a?(Array) && matrix.length == 6
        Prawn::SVG::Matrix3.new(
          matrix[0], matrix[2], matrix[4],
          matrix[1], matrix[3], matrix[5],
          0.0, 0.0, 1.0
        )
      else
        raise ArgumentError, "unexpected matrix format"
      end
    end

    def matrix_for_pdf(matrix)
      # The first two rows, transposed and flattened.
      [matrix.a, matrix.d, matrix.b, matrix.e, matrix.c, matrix.f]
    end

    def translation_matrix(x = 0, y = 0)
      Prawn::SVG::Matrix3.new(1.0, 0.0, x.to_f, 0.0, 1.0, y.to_f, 0.0, 0.0, 1.0)
    end

    def scale_matrix(x = 1, y = x)
      Prawn::SVG::Matrix3.new(x.to_f, 0.0, 0.0, 0.0, y.to_f, 0.0, 0.0, 0.0, 1.0)
    end

    def rotation_matrix(angle, space: :pdf)
      dir = (space == :svg) ? 1.0 : -1.0

      Prawn::SVG::Matrix3.new(
        Math.cos(angle), -dir * Math.sin(angle), 0,
        dir * Math.sin(angle), Math.cos(angle), 0,
        0, 0, 1
      )
    end
  end
end
