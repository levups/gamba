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
      # Points and components drawn for one colour glyph, all its layers together, and for every glyph of the font,
      # in proportion to its glyf table up to a ceiling, as Instance moves them: components repeat the glyphs they
      # name, so a crafted font nesting wide composites would multiply its work at every level, and every glyph drawn
      # is kept as path text, 10 to 40 bytes a point, for the life of the cached font. Twemoji Mozilla's largest emoji
      # draws 2,032, and all of its 3,689 emoji 809,913.
      MAXIMUM_POINTS_PER_GLYPH = 20_000
      MAXIMUM_POINTS = 2_000_000
      MAXIMUM_POINTS_PER_BYTE = 2
      MAXIMUM_POINTS_IN_ALL = 20_000_000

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
        @failure_by_glyph = {}
        # A WOFF counts no more than the bytes it was given could hold, as Instance counts them.
        glyf_size = [file.table("glyf").to_s.bytesize, file.source_size * Instance::MAXIMUM_UNPACKED_BYTES_PER_BYTE].min
        @points_left = [MAXIMUM_POINTS + (MAXIMUM_POINTS_PER_BYTE * glyf_size), MAXIMUM_POINTS_IN_ALL].min
      rescue *File::MALFORMED_FONT_ERRORS => exception
        raise Error, "Malformed font: its COLR or CPAL table: #{exception.message}"
      end

      def color?(glyph)
        @layer_range_by_glyph.key?(glyph)
      end

      def layer_glyphs(glyph)
        layers_of(glyph).map(&:glyph)
      end

      # The layers of a colour glyph, bottom first, as PDF painting operators in font units, and the alphas of its
      # translucent colours, for which the caller adds a graphics state. Layers in the text's colour set none, and so
      # fill with the colour the text is drawn in. A glyph that failed fails again at once, its points counted once.
      def procedure(glyph)
        return @procedure_by_glyph[glyph] if @procedure_by_glyph.key?(glyph)
        raise Error, @failure_by_glyph[glyph] if @failure_by_glyph.key?(glyph)

        glyph_path = GlyphPath.new(@file, [MAXIMUM_POINTS_PER_GLYPH, @points_left].min)
        begin
          @procedure_by_glyph[glyph] = paint(glyph, glyph_path)
        rescue Error, *File::MALFORMED_FONT_ERRORS => exception
          message = exception.message.start_with?("Malformed font") ? exception.message : "Malformed font: colour glyph #{glyph}: #{exception.message}"
          @failure_by_glyph[glyph] = message
          raise Error, message
        ensure
          @points_left -= glyph_path.points_drawn
        end
      end

      def drawable?(glyph)
        procedure(glyph)
        true
      rescue Error
        false
      end

      private

      def paint(glyph, glyph_path)
        operators = +""
        alphas = []
        layers_of(glyph).each do |layer|
          path = glyph_path.operators(layer.glyph)
          next if path.empty?

          color = layer.color
          if color.nil?
            operators << path << "f\n"
          else
            red, green, blue, alpha = color
            next if alpha.zero?

            operators << "q\n" << PDF::Core.real_params([red, green, blue].map { _1 / 255.0 }) << " rg\n"
            if alpha < OPAQUE
              # Replaces the alpha in effect rather than multiplying it: under transparent, this layer ignores it.
              operators << "/A#{alpha} gs\n"
              alphas << alpha
            end
            operators << path << "f\nQ\n"
          end
        end
        [operators.freeze, alphas.freeze]
      end

      def layers_of(glyph)
        first_layer, count = @layer_range_by_glyph.fetch(glyph)
        @layers[first_layer, count]
      end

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
        # A glyph of no layers would paint nothing: it keeps its outline.
        ranges = colr.unpack("@#{base_offset} n#{base_count * 3}").each_slice(3).filter_map do |glyph, first_layer, count|
          raise Error, "Malformed font: a COLR glyph's layers lie past its #{layer_count} layers" if first_layer + count > layer_count

          [glyph, [first_layer, count].freeze] if count.positive?
        end.to_h
        [layers, ranges]
      end
    end

    # A glyph's TrueType outline as PDF path operators, in font units: its quadratic curves turned into the cubic
    # ones PDF draws, its components placed as the glyf table places them.
    class GlyphPath
      include Glyf

      attr_reader :points_drawn

      # Past budget points, glyphs and components counting one each, drawing raises.
      def initialize(file, budget)
        @file = file
        @budget = budget
        @points_drawn = 0
      end

      def operators(glyph)
        path = +""
        contours(glyph, 0).each { append_contour(path, _1) }
        path
      end

      private

      # The glyph's contours, each a list of [x, y, on curve] in the glyph's units.
      def contours(glyph, depth)
        raise Error, "Malformed font: its composite glyphs nest more than #{Instance::MAXIMUM_COMPONENT_DEPTH} deep" if depth > Instance::MAXIMUM_COMPONENT_DEPTH

        # Before the empty glyph returns: components naming one would otherwise multiply for free.
        spend(1)
        data = @file.glyph_data(glyph)
        return [] if data.bytesize < 10

        contour_count = data.unpack1("s>")
        contour_count.negative? ? component_contours(data, depth) : simple_contours(data, contour_count)
      end

      def spend(points)
        @points_drawn += points
        raise Error, "Malformed font: its colour glyphs draw more than #{ColorGlyphs::MAXIMUM_POINTS_PER_GLYPH} points each, or more in all than its size allows" if @points_drawn > @budget
      end

      def simple_contours(data, contour_count)
        end_points = data.unpack("@10 n#{contour_count}")
        raise Error, "contour ends out of order" unless end_points.each_cons(2).all? { |first, last| first < last }
        return [] if contour_count.zero?

        spend(end_points.last + 1)
        flags, xs, ys = read_points(data, 10 + (contour_count * 2), end_points.last + 1)
        points = xs.each_index.map { |index| [xs[index], ys[index], flags[index].anybits?(ON_CURVE)] }
        start = 0
        end_points.map do |last|
          contour = points[start..last]
          start = last + 1
          contour
        end
      end

      # Each component's contours transformed, then offset; a component matching points counts the composite's points
      # in the order of its contours so far.
      def component_contours(data, depth)
        composite_points = []
        read_components(data, @file.glyph_count).flat_map do |component|
          flags = component[:flags]
          matrix = transform_matrix(flags, component[:transform])
          a, b, c, d = matrix
          transformed = contours(component[:glyph], depth + 1).map { |contour| contour.map { |x, y, on| [(a * x) + (c * y), (b * x) + (d * y), on] } }
          x_offset, y_offset = component_offset(flags, component[:arguments], matrix, composite_points, transformed.flatten(1))
          placed = transformed.map { |contour| contour.map { |x, y, on| [x + x_offset, y + y_offset, on] } }
          placed.each { composite_points.concat(_1) }
          placed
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
    end
  end
end
