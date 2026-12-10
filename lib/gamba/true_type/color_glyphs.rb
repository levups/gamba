# frozen_string_literal: true

module Gamba
  module TrueType
    # The colour glyphs of a TrueType font's COLR version 0 table: each a stack of layers, every layer another glyph
    # of the font filled with a colour of one CPAL palette, or with the text's colour. Each is drawn as a PDF content
    # stream of paths, from the layers' glyf outlines.
    class ColorGlyphs
      # A layer's palette index that means the text's own colour (OpenType COLR, "paletteIndex").
      FOREGROUND = 0xFFFF
      COLR_HEADER_SIZE = 14
      BASE_GLYPH_RECORD_SIZE = 6
      LAYER_RECORD_SIZE = 4
      CPAL_HEADER_SIZE = 12
      COLOR_RECORD_SIZE = 4
      OPAQUE = 255
      # Points and components drawn for one colour glyph, all its layers together, and for every glyph of the font:
      # components repeat the glyphs they name, so a crafted font nesting wide composites would multiply its work at
      # every level. Twemoji Mozilla's largest emoji draws 2,032, and all of its 3,689 emoji 809,913.
      MAXIMUM_POINTS_PER_GLYPH = 20_000
      MAXIMUM_POINTS = 2_000_000

      Layer = Data.define(:glyph, :color)

      # Fonts without a COLR and a CPAL table, or with CFF outlines, which these paths do not read, have none.
      def self.for(file, palette)
        raise ArgumentError, "palette: takes the index of one of the font's palettes, such as 0, not #{palette.inspect}" unless palette.is_a?(Integer) && !palette.negative?

        return unless file.outline_format == :true_type && file.table?("COLR") && file.table?("CPAL")

        new(file, palette)
      end

      # Every record is read and checked here, once: a layer outside the font or a colour outside the palette raises.
      def initialize(file, palette)
        @file = file
        colors = read_palette(file.table("CPAL"), palette)
        @layers, @layer_range_by_glyph = read_layers(file.table("COLR"), colors)
        @procedure_by_glyph = {}
        @points_left = MAXIMUM_POINTS
      rescue *File::MALFORMED_FONT_ERRORS => exception
        raise Error, "Malformed font: its COLR or CPAL table: #{exception.message}"
      end

      def color?(glyph)
        @layer_range_by_glyph.key?(glyph)
      end

      def layer_glyphs(glyph)
        first_layer, count = @layer_range_by_glyph.fetch(glyph)
        @layers[first_layer, count].map(&:glyph)
      end

      # The layers of a colour glyph, bottom first, as PDF painting operators in font units. Layers in the text's
      # colour set none, and so fill with the colour the text is drawn in; [[path operators, alpha], …] lets the
      # caller add a graphics state for translucent colours.
      def procedure(glyph)
        @procedure_by_glyph[glyph] ||= begin
          operators = +""
          alphas = []
          glyph_path = GlyphPath.new(@file, [MAXIMUM_POINTS_PER_GLYPH, @points_left].min)
          first_layer, count = @layer_range_by_glyph.fetch(glyph)
          @layers[first_layer, count].each do |layer|
            path = glyph_path.operators(layer.glyph)
            next if path.empty?

            color = layer.color
            if color.nil?
              operators << path << "f\n"
            else
              red, green, blue, alpha = color
              next if alpha.zero?

              operators << "q\n" << [red, green, blue].map { PDF::Core.real(_1 / 255.0) }.join(" ") << " rg\n"
              if alpha < OPAQUE
                operators << "/A#{alpha} gs\n"
                alphas << alpha
              end
              operators << path << "f\nQ\n"
            end
          end
          @points_left -= glyph_path.points_drawn
          [operators.freeze, alphas.uniq.freeze]
        end
      rescue *File::MALFORMED_FONT_ERRORS => exception
        raise Error, "Malformed font: colour glyph #{glyph}: #{exception.message}"
      end

      private

      # The palette's colours as [red, green, blue, alpha]; CPAL stores them blue first.
      def read_palette(cpal, palette)
        raise Error, "Malformed font: its CPAL table is too short" if cpal.bytesize < CPAL_HEADER_SIZE

        entry_count, palette_count, record_count, records_offset = cpal.unpack("@2 n3 N")
        raise Error, "No palette #{palette} in this font: it has #{palette_count}, from 0" if palette >= palette_count
        raise Error, "Malformed font: its CPAL palettes lie outside the table" if CPAL_HEADER_SIZE + (palette_count * 2) > cpal.bytesize

        first_record = cpal.unpack1("@#{CPAL_HEADER_SIZE + (palette * 2)} n")
        unless first_record + entry_count <= record_count && records_offset + (record_count * COLOR_RECORD_SIZE) <= cpal.bytesize
          raise Error, "Malformed font: its CPAL colours lie outside the table"
        end

        cpal.unpack("@#{records_offset + (first_record * COLOR_RECORD_SIZE)} C#{entry_count * COLOR_RECORD_SIZE}").each_slice(4).map do |blue, green, red, alpha|
          [red, green, blue, alpha].freeze
        end
      end

      # The layers, and each colour glyph's range of them: glyphs may share layers, so each keeps a range, not a copy.
      # Version 1 tables begin with the same records: their paint graphs are left to the glyphs' plain outlines.
      def read_layers(colr, colors)
        raise Error, "Malformed font: its COLR table is too short" if colr.bytesize < COLR_HEADER_SIZE

        base_count, base_offset, layer_offset, layer_count = colr.unpack("@2 n N2 n")
        unless base_offset + (base_count * BASE_GLYPH_RECORD_SIZE) <= colr.bytesize && layer_offset + (layer_count * LAYER_RECORD_SIZE) <= colr.bytesize
          raise Error, "Malformed font: its COLR records lie outside the table"
        end

        layers = colr.unpack("@#{layer_offset} n#{layer_count * 2}").each_slice(2).map do |glyph, palette_index|
          raise Error, "Malformed font: a COLR layer draws glyph #{glyph}, past the font's #{@file.glyph_count}" if glyph >= @file.glyph_count

          color = colors[palette_index] unless palette_index == FOREGROUND
          raise Error, "Malformed font: a COLR layer takes colour #{palette_index}, past its palette's #{colors.size}" if color.nil? && palette_index != FOREGROUND

          Layer.new(glyph:, color:)
        end
        ranges = colr.unpack("@#{base_offset} n#{base_count * 3}").each_slice(3).to_h do |glyph, first_layer, count|
          raise Error, "Malformed font: a COLR glyph's layers lie past its #{layer_count} layers" if first_layer + count > layer_count

          [glyph, [first_layer, count].freeze]
        end
        [layers, ranges]
      end
    end

    # A glyph's TrueType outline as PDF path operators, in font units: its quadratic curves turned into the cubic
    # ones PDF draws, its components placed by their offsets and transforms.
    class GlyphPath
      attr_reader :points_drawn

      # Past budget points, glyphs and components counting one each, drawing raises.
      def initialize(file, budget)
        @file = file
        @budget = budget
        @points_drawn = 0
      end

      def operators(glyph)
        path = +""
        append(path, glyph, [1, 0, 0, 1, 0, 0], 0)
        path
      end

      private

      def append(path, glyph, matrix, depth)
        raise Error, "Malformed font: its composite glyphs nest more than #{Instance::MAXIMUM_COMPONENT_DEPTH} deep" if depth > Instance::MAXIMUM_COMPONENT_DEPTH

        # Before the empty glyph returns: components naming one would otherwise multiply for free.
        spend(1)
        data = @file.glyph_data(glyph)
        return if data.bytesize < 10

        contour_count = data.unpack1("s>")
        if contour_count.negative?
          append_components(path, data, matrix, depth)
        else
          append_contours(path, data, contour_count, matrix)
        end
      end

      def spend(points)
        @points_drawn += points
        raise Error, "Malformed font: its colour glyphs draw more than #{ColorGlyphs::MAXIMUM_POINTS_PER_GLYPH} points each, or #{ColorGlyphs::MAXIMUM_POINTS} in all" if @points_drawn > @budget
      end

      def append_contours(path, data, contour_count, matrix)
        end_points = data.unpack("@10 n#{contour_count}")
        raise Error, "contour ends out of order" unless end_points.each_cons(2).all? { |first, last| first < last }
        return if contour_count.zero?

        spend(end_points.last + 1)
        flags, xs, ys = read_points(data, 10 + (contour_count * 2), end_points.last + 1)
        a, b, c, d, e, f = matrix
        points = xs.each_index.map { |index| [(a * xs[index]) + (c * ys[index]) + e, (b * xs[index]) + (d * ys[index]) + f, flags[index].anybits?(Instance::ON_CURVE)] }
        start = 0
        end_points.each do |last|
          append_contour(path, points[start..last])
          start = last + 1
        end
      end

      # From an on-curve point, or the midpoint of the first two when every point is off the curve: between two
      # off-curve points lies an implied on-curve one, their midpoint.
      def append_contour(path, points)
        return if points.size < 2

        first_on = points.index { _1[2] }
        if first_on
          points = points.rotate(first_on)
          start = points.first
          rest = points.drop(1)
        else
          start = midpoint(points.last, points.first)
          rest = points
        end
        path << "#{coordinate(start[0])} #{coordinate(start[1])} m\n"
        current = start
        control = nil
        (rest + [start]).each do |point|
          if point[2]
            control ? append_quadratic(path, current, control, point) : path << "#{coordinate(point[0])} #{coordinate(point[1])} l\n"
            current = point
            control = nil
          elsif control
            on = midpoint(control, point)
            append_quadratic(path, current, control, on)
            current = on
            control = point
          else
            control = point
          end
        end
        path << "h\n"
      end

      def midpoint(first, second)
        [(first[0] + second[0]) / 2.0, (first[1] + second[1]) / 2.0, true]
      end

      # The cubic curve of a quadratic one: each control point two thirds of the way from an end to its control.
      def append_quadratic(path, from, control, to)
        first = [from[0] + ((control[0] - from[0]) * 2) / 3.0, from[1] + ((control[1] - from[1]) * 2) / 3.0]
        second = [to[0] + ((control[0] - to[0]) * 2) / 3.0, to[1] + ((control[1] - to[1]) * 2) / 3.0]
        path << [*first, *second, to[0], to[1]].map { coordinate(_1) }.join(" ") << " c\n"
      end

      def coordinate(value)
        rounded = value.round(2)
        (rounded == rounded.to_i) ? rounded.to_i.to_s : rounded.to_f.to_s
      end

      # Flags, then x coordinates, then y coordinates, each stored as a difference from the point before.
      def read_points(data, position, point_count)
        instruction_length = data.unpack1("@#{position} n") or raise Error, "simple glyph truncated"
        position += 2 + instruction_length
        flags = []
        while flags.size < point_count
          flag = data.getbyte(position) or raise Error, "simple glyph truncated in its flags"
          position += 1
          repeat = 1
          if flag.anybits?(Instance::REPEAT)
            repeat += data.getbyte(position) || raise(Error, "simple glyph truncated in its flags")
            position += 1
          end
          repeat.times { flags << flag }
        end
        flags = flags.first(point_count)
        xs, position = read_coordinates(data, position, flags, Instance::X_SHORT, Instance::X_SAME_OR_POSITIVE)
        ys, = read_coordinates(data, position, flags, Instance::Y_SHORT, Instance::Y_SAME_OR_POSITIVE)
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

      # Each component's transform, then its offset, composed with the matrix of the glyph that holds it. Components
      # placed by matching points instead of an offset are drawn at the origin.
      def append_components(path, data, matrix, depth)
        position = 10
        loop do
          raise Error, "composite glyph truncated" if position + 4 > data.bytesize

          flags, component = data.unpack("@#{position} n2")
          raise Error, "component #{component} beyond the font's #{@file.glyph_count} glyphs" if component >= @file.glyph_count

          position += 4
          arguments = data.unpack("@#{position} #{argument_directive(flags)}")
          position += flags.anybits?(Instance::ARGUMENTS_ARE_WORDS) ? 4 : 2
          size = transform_size(flags)
          transform = data.byteslice(position, size)
          raise Error, "composite glyph truncated" if arguments.any?(nil) || transform.nil? || transform.bytesize < size

          position += size
          x_offset, y_offset = flags.anybits?(Instance::ARGUMENTS_ARE_XY_VALUES) ? arguments : [0, 0]
          append(path, component, compose(matrix, [*transform_matrix(flags, transform), x_offset, y_offset]), depth + 1)
          break if flags.nobits?(Instance::MORE_COMPONENTS)
        end
      end

      def argument_directive(flags)
        directives = flags.anybits?(Instance::ARGUMENTS_ARE_XY_VALUES) ? %w[s>2 c2] : %w[n2 C2]
        directives[flags.anybits?(Instance::ARGUMENTS_ARE_WORDS) ? 0 : 1]
      end

      def transform_size(flags)
        if flags.anybits?(Instance::HAS_SCALE) then 2
        elsif flags.anybits?(Instance::HAS_X_AND_Y_SCALE) then 4
        elsif flags.anybits?(Instance::HAS_TWO_BY_TWO) then 8
        else 0
        end
      end

      def transform_matrix(flags, transform)
        values = transform.unpack("s>*").map { _1 / Instance::F2DOT14 }
        if flags.anybits?(Instance::HAS_SCALE) then [values[0], 0, 0, values[0]]
        elsif flags.anybits?(Instance::HAS_X_AND_Y_SCALE) then [values[0], 0, 0, values[1]]
        elsif flags.anybits?(Instance::HAS_TWO_BY_TWO) then values
        else [1, 0, 0, 1]
        end
      end

      # The component's matrix, then the outer one: a point goes through the inner transform first.
      def compose(outer, inner)
        a, b, c, d, e, f = outer
        ia, ib, ic, id, ie, iff = inner
        [(ia * a) + (ib * c), (ia * b) + (ib * d), (ic * a) + (id * c), (ic * b) + (id * d), (ie * a) + (iff * c) + e, (ie * b) + (iff * d) + f]
      end
    end
  end
end
