# frozen_string_literal: true

module Gamba
  module Layout
    # Lines and rectangles at fixed places on the current page, outside the flow: crop marks around a card printed
    # on a larger sheet, a fold line. Points are [x, y] from the page's bottom left corner, as in the PDF. What it
    # draws only decorates the page: an artifact in a tagged document, which readers skip.
    class Canvas
      STROKE_OPTIONS = %i[line_width color dash opacity].freeze

      def initialize(prawn)
        @prawn = prawn
      end

      def line(from, to, **stroke)
        check_point(:from, from)
        check_point(:to, to)
        stroked(stroke) { @prawn.stroke_line(from, to) }
      end

      # Its top left corner at [x, y].
      def rectangle(top_left, width, height, **stroke)
        check_point(:top_left, top_left)
        raise ArgumentError, "a rectangle is #{width.inspect} by #{height.inspect}: give its width and height in points, above 0" unless [width, height].all? { _1.is_a?(Numeric) && _1.positive? }

        stroked(stroke) { @prawn.stroke_rectangle(top_left, width, height) }
      end

      private

      def check_point(name, point)
        return if point.is_a?(Array) && point.size == 2 && point.all?(Numeric)

        raise ArgumentError, "#{name} is #{point.inspect}: give a point, [x, y] in points from the page's bottom left corner"
      end

      # dash is the length of a dash, or [dash, space]; opacity from 0, transparent, to 1, opaque.
      def stroked(stroke)
        Styles.check_options(stroke, STROKE_OPTIONS)
        line_width, color, dash, opacity = stroke.values_at(*STROKE_OPTIONS)
        Styles.check_color(:color, color)
        check_stroke(line_width, dash, opacity)
        @prawn.save_graphics_state do
          @prawn.line_width(line_width || 1)
          @prawn.stroke_color(color || "000000")
          dash_pattern(dash)
          opacity ? @prawn.transparent(opacity) { yield } : yield
        end
        self
      end

      def check_stroke(line_width, dash, opacity)
        if line_width && !(line_width.is_a?(Numeric) && line_width.positive?)
          raise ArgumentError, "line_width is #{line_width.inspect}: give a width in points, above 0"
        end
        if opacity && !(opacity.is_a?(Numeric) && opacity.between?(0, 1))
          raise ArgumentError, "opacity is #{opacity.inspect}: give a number from 0, transparent, to 1, opaque"
        end
        return if dash.nil? || (dash.is_a?(Numeric) && dash.positive?) || (dash.is_a?(Array) && dash.size == 2 && dash.all? { _1.is_a?(Numeric) && _1.positive? })

        raise ArgumentError, "dash is #{dash.inspect}: give the length of a dash, or [dash, space], in points above 0"
      end

      def dash_pattern(dash)
        case dash
        when nil then nil
        when Array then @prawn.dash(dash[0], space: dash[1])
        else @prawn.dash(dash)
        end
      end
    end
  end
end
