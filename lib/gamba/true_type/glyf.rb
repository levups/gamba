# frozen_string_literal: true

module Gamba
  module TrueType
    # Readers of glyf table records, shared by what moves glyphs (Instance) and what draws them (GlyphPath).
    module Glyf
      F2DOT14 = 16_384.0
      # Simple glyph flags (OpenType 'glyf' table).
      ON_CURVE = 0x01
      X_SHORT = 0x02
      Y_SHORT = 0x04
      REPEAT = 0x08
      X_SAME_OR_POSITIVE = 0x10
      Y_SAME_OR_POSITIVE = 0x20
      OVERLAP_SIMPLE = 0x40
      # Composite glyph flags.
      ARGUMENTS_ARE_WORDS = 0x0001
      ARGUMENTS_ARE_XY_VALUES = 0x0002
      HAS_SCALE = 0x0008
      MORE_COMPONENTS = 0x0020
      HAS_X_AND_Y_SCALE = 0x0040
      HAS_TWO_BY_TWO = 0x0080
      HAS_INSTRUCTIONS = 0x0100
      SCALED_COMPONENT_OFFSET = 0x0800
      UNSCALED_COMPONENT_OFFSET = 0x1000

      private

      # Flags, then x coordinates, then y coordinates, each stored as a difference from the point before.
      def read_points(data, position, point_count)
        instruction_length = data.unpack1("@#{position} n") or raise Error, "simple glyph truncated"
        position += 2 + instruction_length
        flags = []
        while flags.size < point_count
          flag = data.getbyte(position) or raise Error, "simple glyph truncated in its flags"
          position += 1
          repeat = 1
          if flag.anybits?(REPEAT)
            repeat += data.getbyte(position) || raise(Error, "simple glyph truncated in its flags")
            position += 1
          end
          repeat.times { flags << flag }
        end
        flags = flags.first(point_count)
        xs, position = read_coordinates(data, position, flags, X_SHORT, X_SAME_OR_POSITIVE)
        ys, = read_coordinates(data, position, flags, Y_SHORT, Y_SAME_OR_POSITIVE)
        [flags, xs, ys]
      end

      def read_coordinates(data, position, flags, short, same_or_positive)
        value = 0
        coordinates = flags.map do |flag|
          if flag.anybits?(short)
            byte = data.getbyte(position) or raise Error, "simple glyph truncated in its coordinates"
            position += 1
            value += flag.anybits?(same_or_positive) ? byte : -byte
          elsif flag.nobits?(same_or_positive)
            value += data.unpack1("@#{position} s>") || raise(Error, "simple glyph truncated in its coordinates")
            position += 2
          end
          value
        end
        [coordinates, position]
      end

      def read_components(data, glyph_count)
        components = []
        position = 10
        loop do
          raise Error, "composite glyph truncated" if position + 4 > data.bytesize

          flags, component_glyph = data.unpack("@#{position} n2")
          raise Error, "component #{component_glyph} beyond the font's #{glyph_count} glyphs" if component_glyph >= glyph_count

          position += 4
          arguments = data.unpack("@#{position} #{argument_directive(flags)}")
          position += flags.anybits?(ARGUMENTS_ARE_WORDS) ? 4 : 2
          transform_size = if flags.anybits?(HAS_SCALE) then 2
          elsif flags.anybits?(HAS_X_AND_Y_SCALE) then 4
          elsif flags.anybits?(HAS_TWO_BY_TWO) then 8
          else 0
          end
          transform = data.byteslice(position, transform_size)
          raise Error, "composite glyph truncated" if arguments.any?(nil) || transform.bytesize < transform_size

          position += transform_size
          components << {flags:, glyph: component_glyph, arguments:, transform:}
          break if flags.nobits?(MORE_COMPONENTS)
        end
        components
      end

      # Offsets are signed, point numbers (to match points instead) unsigned; words or bytes.
      def argument_directive(flags)
        directives = flags.anybits?(ARGUMENTS_ARE_XY_VALUES) ? %w[s>2 c2] : %w[n2 C2]
        directives[flags.anybits?(ARGUMENTS_ARE_WORDS) ? 0 : 1]
      end

      def transform_matrix(flags, transform)
        values = transform.unpack("s>*").map { _1 / F2DOT14 }
        if flags.anybits?(HAS_SCALE) then [values[0], 0, 0, values[0]]
        elsif flags.anybits?(HAS_X_AND_Y_SCALE) then [values[0], 0, 0, values[1]]
        elsif flags.anybits?(HAS_TWO_BY_TWO) then values
        else [1, 0, 0, 1]
        end
      end

      # A component's offset: its arguments, scaled by its transform too when its flags say so, or what brings its
      # transformed point to the composite's point they name, both points [x, y, …].
      def component_offset(flags, arguments, matrix, composite_points, component_points)
        if flags.anybits?(ARGUMENTS_ARE_XY_VALUES)
          x_offset, y_offset = arguments
          return [x_offset, y_offset] unless flags.anybits?(SCALED_COMPONENT_OFFSET) && flags.nobits?(UNSCALED_COMPONENT_OFFSET)

          a, b, c, d = matrix
          [(a * x_offset) + (c * y_offset), (b * x_offset) + (d * y_offset)]
        else
          composite_point = composite_points[arguments[0]]
          component_point = component_points[arguments[1]]
          raise Error, "a component matches its point #{arguments[1]} to point #{arguments[0]}, and one does not exist" unless composite_point && component_point

          [composite_point[0] - component_point[0], composite_point[1] - component_point[1]]
        end
      end
    end
  end
end
