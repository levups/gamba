# frozen_string_literal: true

module Gamba
  module TrueType
    # One position in the design space of a variable TrueType font (OpenType font variations): its outlines and
    # advance widths moved by the font's gvar and HVAR deltas, as a static font of that weight or width draws them.
    # Glyphs are moved when first read, and lose their hinting, which variable fonts adjust through tables this
    # does not apply.
    class Instance
      Axis = Data.define(:tag, :minimum, :default, :maximum)
      Named = Data.define(:name, :coordinates, :postscript_name_id)

      # The tables a static instance no longer has: variations, and the hinting they would have varied.
      DROPPED_TABLES = ["fvar", "gvar", "avar", "HVAR", "VVAR", "MVAR", "STAT", "cvar", "cvt ", "fpgm", "prep"].freeze
      F2DOT14 = 16_384.0
      FIXED = 65_536.0
      PHANTOM_POINT_COUNT = 4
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
      # Tuple variation flags (OpenType 'gvar' table).
      SHARED_POINT_NUMBERS = 0x8000
      TUPLE_COUNT_MASK = 0x0FFF
      EMBEDDED_PEAK_TUPLE = 0x8000
      INTERMEDIATE_REGION = 0x4000
      PRIVATE_POINT_NUMBERS = 0x2000
      TUPLE_INDEX_MASK = 0x0FFF
      POINTS_ARE_WORDS = 0x80
      DELTAS_ARE_ZERO = 0x80
      DELTAS_ARE_WORDS = 0x40
      DELTAS_ARE_LONGS = 0xC0
      # Components of components: fonts nest two or three deep, a crafted one would recurse until the stack ends.
      MAXIMUM_COMPONENT_DEPTH = 16
      NESTED_TOO_DEEP = "Malformed font: its composite glyphs nest more than #{MAXIMUM_COMPONENT_DEPTH} deep".freeze
      # Point numbers are 16-bit: a composite whose components add up to more cannot be matched point to point.
      MAXIMUM_COMPOSITE_POINTS = 65_535
      # Points read and moved by the variations that apply, at each level of nested components, and components and
      # variation headers walked, summed over every glyph of the font for the life of the cached instance. Drawing
      # every glyph counts 9.3 million in Noto Serif KR (24,910 glyphs), 3.9 million in Noto Sans KR (24,964), 621,000
      # in SF Pro (2,954, half of them composites): at most 0.91 per byte of glyf and gvar (STIX Two Text), and 23% of
      # the ceiling, in the fonts tried. The floor leaves room for fonts built of composites,
      # which count their components' points in a few bytes each. Crafted glyphs of 65,536 points in a few hundred
      # bytes, under 4,095 variations or as components of a thousand composites, would take minutes and gigabytes:
      # the work and memory stay in proportion to the font's size, up to a ceiling. 65,535 glyphs as detailed as
      # Noto Serif KR's would move 24 million points; 40 million take 15 seconds, where a crafted font of 60 MB would
      # otherwise take 45. The budget is each position's, as each font file has its own: a document that draws a font
      # at ten positions may take ten times as long as at one.
      MAXIMUM_POINTS_MOVED = 2_000_000
      MAXIMUM_POINTS_MOVED_PER_BYTE = 2
      MAXIMUM_POINTS_MOVED_IN_ALL = 40_000_000
      # A variation's header, read even where it does not apply, takes as long as three points moved.
      TUPLE_HEADER_POINTS = 3
      # Bytes of glyf and gvar counted per byte given: real WOFF 2 fonts unpack them 1.2 to 1.8 times, a crafted WOFF
      # of zeros a thousand times.
      MAXIMUM_UNPACKED_BYTES_PER_BYTE = 10
      # Region indices and deltas HVAR's advances read, each item once: a real font reads its glyph count times the
      # few regions of each (Noto Sans SC, 31,037). Item data offsets that overlap would have a crafted font of 65,535
      # regions read them for every glyph.
      MAXIMUM_HVAR_VALUES_READ = 4_000_000

      attr_reader :coordinates, :named

      def self.format_value(value)
        (value == value.round) ? value.round.to_s : value.to_s
      end

      # Checked before the font is read: a font's malformed data raises Error, a wrong argument ArgumentError. false,
      # as `bold && {wght: 700}` gives, is left out as nil is.
      def self.check_arguments(variations, instance)
        raise ArgumentError, "variations: takes a hash of axis tags and values, such as {wght: 600}" if variations && !variations.is_a?(Hash)
        raise ArgumentError, "instance: takes the name of one of the font's named instances, such as \"SemiBold\"" if instance && !instance.is_a?(String)
        return unless variations

        variations.each do |tag, value|
          raise ArgumentError, "variations: takes axis tags, such as :wght, not #{tag.inspect}" unless tag.is_a?(Symbol) || tag.is_a?(String)
          raise ArgumentError, "variations: takes axis tags of ASCII characters, not #{tag.inspect}" unless tag.to_s.ascii_only?
          raise ArgumentError, "variations: takes numbers, not #{value.inspect} for #{tag.inspect}" unless value.is_a?(Numeric) && value.to_f.finite?
        end
        # {wght: 700, "wght" => 500} would leave whichever comes last, and share a cache key with its reverse.
        twice = variations.keys.map(&:to_s).tally.find { |_tag, count| count > 1 }
        raise ArgumentError, "variations: takes each axis once, not #{twice[0]} twice" if twice
      end

      # A position as caches key it, once checked: {wght: 700} and {"wght" => 700.0} are one, nil and false too.
      def self.cache_key(variations)
        return unless variations

        variations.map { |tag, value| [tag.to_s, value.to_f] }.sort!
      end

      # instance: starts from a named instance's position, which variations: then moves.
      def initialize(file, variations: nil, instance: nil)
        @file = file
        @axes, @named_instances = read_fvar
        raise Error, "Variations need TrueType outlines: #{file.postscript_name} has none" unless file.outline_format == :true_type

        @coordinates = user_coordinates(instance && find_named(instance), variations || {})
        @named = @named_instances.find { _1.coordinates == @coordinates }
        @normalized = apply_avar(@axes.map { |axis| normalize(axis, @coordinates.fetch(axis.tag)) })
        @gvar = file.table("gvar")
        # Read and checked once: a malformed header would otherwise be read again for each glyph drawn.
        @glyph_variation_offsets, @shared_tuples = read_gvar_header if @gvar
        @hvar = file.table("HVAR")
        @outline_by_glyph = {}
        @failure_by_glyph = {}
        @too_deep_from_by_glyph = {}
        @scalar_by_shared_tuple = {}
        @points_moved = 0
        font_size = [@gvar.to_s.bytesize + file.table("glyf").to_s.bytesize, file.source_size * MAXIMUM_UNPACKED_BYTES_PER_BYTE].min
        @maximum_points_moved = [MAXIMUM_POINTS_MOVED + (MAXIMUM_POINTS_MOVED_PER_BYTE * font_size), MAXIMUM_POINTS_MOVED_IN_ALL].min
        @hvar_values_read = 0
      end

      # The instance's glyph, as glyf stores it: its outline moved to this position, without instructions.
      def glyph_data(glyph)
        outline(glyph).fetch(:data)
      end

      def left_side_bearing(glyph)
        outline(glyph).fetch(:left_side_bearing)
      end

      # The advance of each glyph: HVAR's deltas when the font has them, else those of each glyph's phantom points.
      def advance_widths(default_widths)
        if @hvar
          hvar_advance_widths(default_widths)
        else
          # Each glyph's outline is moved for its advance, so only those asked for are.
          Hash.new { |widths, glyph| widths[glyph] = outline(glyph).fetch(:advance) if glyph.is_a?(Integer) && glyph.between?(0, @file.glyph_count - 1) }
        end
      end

      # The default's head macStyle, bold and italic as a static font of this position sets them: bold from wght 600,
      # where CSS starts calling a weight bold, italic on the ital axis or along a slant.
      def mac_style(default)
        weight, italic, slant = @coordinates.values_at("wght", "ital", "slnt")
        style = default
        style = (weight >= 600) ? style | 1 : style & ~1 if weight
        style = (italic.to_f >= 0.5 || !slant.to_f.zero?) ? style | 2 : style & ~2 if italic || slant
        style
      end

      private

      def read_fvar
        fvar = @file.table("fvar") or raise Error, "Not a variable font: #{@file.postscript_name} has no fvar table"
        axes_offset, axis_count, axis_size, instance_count, instance_size = fvar.unpack("@4 n x2 n4")
        raise Error, "Malformed font: its fvar table declares no axes" if axis_count.to_i.zero? || axis_size.to_i < 20
        # Records that overlap would read the table's bytes over and over: each must hold its values, and all fit.
        raise Error, "Malformed font: its fvar instances are #{instance_size} bytes, for #{axis_count} axes" if instance_size.to_i < (axis_count * 4) + 4
        raise Error, "Malformed font: its fvar records run past the table" if axes_offset.to_i + (axis_count * axis_size) + (instance_count.to_i * instance_size) > fvar.bytesize

        axes = Array.new(axis_count) do |index|
          tag, minimum, default, maximum = fvar.unpack("@#{axes_offset + (index * axis_size)} a4 l>3")
          raise Error, "Malformed font: its fvar axis tag #{tag.inspect} is not four ASCII characters" unless tag.bytes.all? { _1.between?(0x20, 0x7E) }

          Axis.new(tag:, minimum: minimum / FIXED, default: default / FIXED, maximum: maximum / FIXED)
        end
        instances_offset = axes_offset + (axis_count * axis_size)
        named_instances = Array.new(instance_count) do |index|
          start = instances_offset + (index * instance_size)
          name_id, *values = fvar.unpack("@#{start} n x2 l>#{axis_count}")
          postscript_name_id = fvar.unpack1("@#{start + 4 + (axis_count * 4)} n") if instance_size >= (axis_count * 4) + 6
          coordinates = axes.zip(values).to_h { |axis, value| [axis.tag, value / FIXED] }
          Named.new(name: @file.name_string(name_id, english: true), coordinates:, postscript_name_id:)
        end
        [axes, named_instances]
      end

      def find_named(name)
        @named_instances.find { _1.name == name } ||
          raise(Error, "No instance #{name.inspect} in #{@file.postscript_name}: its instances are #{@named_instances.filter_map(&:name).join(", ")}")
      end

      # Each axis at its default, then at the named instance's position, then where variations: puts it, clamped to
      # the axis's range as CSS clamps font-variation-settings.
      def user_coordinates(named, variations)
        coordinates = @axes.to_h { [_1.tag, _1.default] }
        coordinates.merge!(named.coordinates) if named
        variations.each do |tag, value|
          axis = @axes.find { _1.tag == tag.to_s } ||
            raise(Error, "No #{tag} axis in #{@file.postscript_name}: its axes are #{@axes.map { "#{_1.tag} (#{Instance.format_value(_1.minimum)} to #{Instance.format_value(_1.maximum)})" }.join(", ")}")
          coordinates[axis.tag] = value.to_f.clamp(axis.minimum, axis.maximum)
        end
        coordinates
      end

      def normalize(axis, value)
        normalized =
          if value < axis.default then (value - axis.default) / (axis.default - axis.minimum)
          elsif value > axis.default then (value - axis.default) / (axis.maximum - axis.default)
          else 0.0
          end
        normalized.clamp(-1.0, 1.0)
      end

      def to_f2dot14(value)
        (value * F2DOT14 + 0.5).floor / F2DOT14
      end

      # avar's segment maps, one per axis: each a piecewise linear map of normalized coordinates.
      def apply_avar(normalized)
        avar = @file.table("avar")
        return normalized.map { to_f2dot14(_1) } unless avar

        version = avar.unpack1("n")
        raise Error, "avar version #{version} is not supported: only version 1's segment maps are" unless version == 1

        axis_count = avar.unpack1("@6 n")
        raise Error, "Malformed font: its avar table maps #{axis_count} axes, its fvar declares #{@axes.size}" unless axis_count == @axes.size

        position = 8
        normalized.map do |value|
          pair_count = avar.unpack1("@#{position} n")
          values = avar.unpack("@#{position + 2} s>#{pair_count * 2}")
          raise Error, "Malformed font: its avar table runs past its end" if values.any?(nil)

          pairs = values.map { _1 / F2DOT14 }.each_slice(2).to_a
          position += 2 + (pair_count * 4)
          to_f2dot14(piecewise_linear(value, pairs))
        end
      end

      def piecewise_linear(value, pairs)
        return value if pairs.empty?

        exact = pairs.find { |from, _| from == value }
        return exact[1] if exact
        return value + pairs.first[1] - pairs.first[0] if value < pairs.first[0]
        return value + pairs.last[1] - pairs.last[0] if value > pairs.last[0]

        lower, upper = pairs.each_cons(2).find { |(from, _), (to, _)| from < value && value < to }
        # Pairs out of order (a malformed font) may surround no value: it is left as it is.
        return value unless lower

        lower[1] + ((upper[1] - lower[1]) * (value - lower[0]) / (upper[0] - lower[0]))
      end

      # How much of a variation applies here: 1 at its peak, falling to 0 at the edges of its region, as the
      # OpenType specification's "Algorithm for interpolation of instance values" computes it.
      def scalar(peaks, starts, ends)
        peaks.each_with_index.reduce(1.0) do |scalar, (peak, axis)|
          next scalar if peak.zero?

          start = starts ? starts[axis] : [peak, 0.0].min
          finish = ends ? ends[axis] : [peak, 0.0].max
          next scalar if start > peak || peak > finish || (start.negative? && finish.positive?)

          value = @normalized[axis]
          next scalar if value == peak
          return 0.0 if value <= start || finish <= value

          scalar * ((value < peak) ? (value - start) / (peak - start) : (finish - value) / (finish - peak))
        end
      end

      def outline(glyph)
        instanced_outline(glyph, 0)
      rescue Error, *File::MALFORMED_FONT_ERRORS => exception
        raise if exception.message.start_with?("Malformed font")

        raise Error, "Malformed font: glyph #{glyph}: #{exception.message}"
      end

      def instanced_outline(glyph, depth)
        # Checked before the caches: composites read back the points of those they hold, cached or not.
        raise Error, NESTED_TOO_DEEP if depth > MAXIMUM_COMPONENT_DEPTH || depth >= @too_deep_from_by_glyph.fetch(glyph, depth + 1)
        return @outline_by_glyph[glyph] if @outline_by_glyph.key?(glyph)
        # A glyph that failed fails again without counting its points again.
        raise Error, @failure_by_glyph[glyph] if @failure_by_glyph.key?(glyph)

        begin
          @outline_by_glyph[glyph] = read_outline(glyph, depth)
        rescue Error, *File::MALFORMED_FONT_ERRORS => exception
          # Too deep from where it was reached, a component is not too deep from itself: only the glyph drawn fails,
          # and the component fails at once from as deep, rather than read its components again, uncounted.
          if depth.positive? && exception.message == NESTED_TOO_DEEP
            @too_deep_from_by_glyph[glyph] = depth
          else
            @failure_by_glyph[glyph] = exception.message
          end
          raise
        end
      end

      def read_outline(glyph, depth)
        data = @file.default_glyph_data(glyph)
        contour_count = (data.bytesize >= 10) ? data.unpack1("s>") : nil
        if contour_count.nil? then empty_outline(glyph)
        elsif contour_count.negative? then composite_outline(glyph, data, depth)
        else simple_outline(glyph, data, contour_count)
        end
      end

      def empty_outline(glyph)
        deltas = glyph_deltas(glyph, [], [])
        {data: "".b, **phantom_metrics(glyph, 0, 0, deltas, 0)}
      end

      # A moved glyph's points, read back from its moved data when a composite needs them: kept as glyf stores them, a
      # few bytes a point, rather than as arrays of 40 bytes each. Each point and component read counts.
      def moved_points(glyph, depth)
        data = instanced_outline(glyph, depth).fetch(:data)
        contour_count = (data.bytesize >= 10) ? data.unpack1("s>") : 0
        if contour_count.negative?
          components = read_components(data)
          count_points(components.size)
          components.each_with_object([]) { |component, points| points.concat(component_points(component, component[:flags], component[:arguments], points, depth)) }
        elsif contour_count.zero?
          []
        else
          point_count = data.unpack1("@#{8 + (contour_count * 2)} n") + 1
          count_points(point_count)
          _flags, xs, ys = read_points(data, 10 + (contour_count * 2), point_count)
          xs.zip(ys)
        end
      end

      def simple_outline(glyph, data, contour_count)
        end_points = data.unpack("@10 n#{contour_count}")
        raise Error, "contour ends out of order" unless end_points.each_cons(2).all? { |first, last| first < last }

        point_count = contour_count.zero? ? 0 : end_points.last + 1
        default_x_min = data.unpack1("@2 s>")
        count_points(point_count)
        flags, xs, ys = read_points(data, 10 + (contour_count * 2), point_count)
        deltas = glyph_deltas(glyph, end_points, xs.zip(ys))
        xs = xs.each_index.map { |index| (xs[index] + deltas[index][0] + 0.5).floor }
        ys = ys.each_index.map { |index| (ys[index] + deltas[index][1] + 0.5).floor }
        bounds = point_count.zero? ? [0, 0, 0, 0] : [xs.min, ys.min, xs.max, ys.max]
        encoded = encode_simple(contour_count, end_points, flags, xs, ys, bounds)
        {data: encoded, **phantom_metrics(glyph, default_x_min, bounds[0], deltas, point_count)}
      end

      # Flags, then x coordinates, then y coordinates, each stored as a difference from the point before.
      def read_points(data, position, point_count)
        instruction_length = data.unpack1("@#{position} n")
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

      def encode_simple(contour_count, end_points, flags, xs, ys, bounds)
        raise Error, "a moved glyph reaches past 32,767 units" unless bounds.all? { _1.between?(-32_768, 32_767) }

        new_flags = []
        x_bytes = +"".b
        y_bytes = +"".b
        previous_x = previous_y = 0
        flags.each_with_index do |flag, index|
          new_flag = flag & (ON_CURVE | ((index == 0) ? OVERLAP_SIMPLE : 0))
          new_flag |= encode_coordinate(xs[index] - previous_x, x_bytes, X_SHORT, X_SAME_OR_POSITIVE)
          new_flag |= encode_coordinate(ys[index] - previous_y, y_bytes, Y_SHORT, Y_SAME_OR_POSITIVE)
          new_flags << new_flag
          previous_x = xs[index]
          previous_y = ys[index]
        end
        [contour_count, *bounds].pack("s>5") << end_points.pack("n*") << "\x00\x00".b << new_flags.pack("C*") << x_bytes << y_bytes
      end

      def encode_coordinate(difference, bytes, short, same_or_positive)
        if difference.zero?
          same_or_positive
        elsif difference.abs <= 255
          bytes << difference.abs
          short | (difference.positive? ? same_or_positive : 0)
        else
          raise Error, "a moved glyph's points lie more than 32,767 units apart" unless difference.between?(-32_768, 32_767)

          bytes << [difference].pack("s>")
          0
        end
      end

      # Each component's offset is a point that moves. Its bounds are those of its components' points, transformed and
      # moved, as fontTools computes them.
      def composite_outline(glyph, data, depth)
        components = read_components(data)
        offsets = components.map { |component| component[:flags].anybits?(ARGUMENTS_ARE_XY_VALUES) ? component[:arguments] : [0, 0] }
        deltas = glyph_deltas(glyph, nil, offsets)
        points = []
        encoded = data.byteslice(0, 10)
        components.each_with_index do |component, index|
          flags = component[:flags] & ~HAS_INSTRUCTIONS
          flags |= MORE_COMPONENTS if index < components.size - 1
          arguments = component[:arguments]
          if flags.anybits?(ARGUMENTS_ARE_XY_VALUES)
            arguments = arguments.each_with_index.map { |argument, axis| (argument + deltas[index][axis] + 0.5).floor }
            raise Error, "a moved component reaches past 32,767 units" unless arguments.all? { _1.between?(-32_768, 32_767) }

            flags |= ARGUMENTS_ARE_WORDS unless arguments.all? { _1.between?(-128, 127) }
          end
          points.concat(component_points(component, flags, arguments, points, depth))
          raise Error, "a composite glyph holds more than #{MAXIMUM_COMPOSITE_POINTS} points" if points.size > MAXIMUM_COMPOSITE_POINTS

          encoded << [flags, component[:glyph]].pack("n2") << arguments.pack(argument_directive(flags)) << component[:transform]
        end
        bounds = [0, 0, 0, 0]
        unless points.empty?
          xs, ys = points.transpose
          bounds = [xs.min, ys.min, xs.max, ys.max].map! { (_1 + 0.5).floor }
        end
        raise Error, "a moved composite glyph reaches past 32,767 units" unless bounds.all? { _1.between?(-32_768, 32_767) }

        encoded[2, 8] = bounds.pack("s>4")
        {data: encoded, **phantom_metrics(glyph, data.unpack1("@2 s>"), bounds[0], deltas, components.size)}
      end

      def read_components(data)
        components = []
        position = 10
        loop do
          raise Error, "composite glyph truncated" if position + 4 > data.bytesize

          flags, component_glyph = data.unpack("@#{position} n2")
          raise Error, "component #{component_glyph} beyond the font's #{@file.glyph_count} glyphs" if component_glyph >= @file.glyph_count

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

      # The component's moved points, transformed, then offset: by its arguments, scaled too when its flags say so, or
      # so that its point matches the composite's point they name. Each level of nested components moves its points
      # again, and counts them again.
      def component_points(component, flags, arguments, composite_points, depth)
        a, b, c, d = transform_matrix(flags, component[:transform])
        points = moved_points(component[:glyph], depth + 1)
        count_points(points.size)
        transformed = points.map { |x, y| [(a * x) + (c * y), (b * x) + (d * y)] }
        if flags.anybits?(ARGUMENTS_ARE_XY_VALUES)
          x_offset, y_offset = arguments
          x_offset, y_offset = (a * x_offset) + (c * y_offset), (b * x_offset) + (d * y_offset) if flags.anybits?(SCALED_COMPONENT_OFFSET) && flags.nobits?(UNSCALED_COMPONENT_OFFSET)
        else
          composite_point = composite_points[arguments[0]]
          component_point = transformed[arguments[1]]
          raise Error, "a component matches its point #{arguments[1]} to point #{arguments[0]}, and one does not exist" unless composite_point && component_point

          x_offset = composite_point[0] - component_point[0]
          y_offset = composite_point[1] - component_point[1]
        end
        transformed.map { |x, y| [x + x_offset, y + y_offset] }
      end

      def transform_matrix(flags, transform)
        values = transform.unpack("s>*").map { _1 / F2DOT14 }
        if flags.anybits?(HAS_SCALE) then [values[0], 0, 0, values[0]]
        elsif flags.anybits?(HAS_X_AND_Y_SCALE) then [values[0], 0, 0, values[1]]
        elsif flags.anybits?(HAS_TWO_BY_TWO) then values
        else [1, 0, 0, 1]
        end
      end

      # The phantom points, after the outline's: the first at x_min - lsb, the second an advance to its right. Once
      # moved, they give the advance and the side bearing, each rounded once, as fontTools' _setCoordinates rounds them.
      def phantom_metrics(glyph, default_x_min, x_min, deltas, point_count)
        left_side_bearing = @file.default_left_side_bearing(glyph)
        left = default_x_min - ((left_side_bearing >= 0x8000) ? left_side_bearing - 0x10000 : left_side_bearing)
        right = left + @file.default_advance_widths[glyph]
        moved_left = left + deltas[point_count][0]
        moved_right = right + deltas[point_count + 1][0]
        advance = [(moved_right - moved_left + 0.5).floor, 0].max
        left_side_bearing = (x_min - moved_left + 0.5).floor
        raise Error, "a moved glyph's metrics reach past 32,767 units" unless advance <= 65_535 && left_side_bearing.between?(-32_768, 32_767)

        {advance:, left_side_bearing:}
      end

      # The x and y deltas of each point, the four phantom points last, summed over the variations that apply here.
      # End points given: a simple glyph, whose points a variation leaves out are interpolated (IUP) from its others.
      def glyph_deltas(glyph, end_points, points)
        total = points.size + PHANTOM_POINT_COUNT
        deltas = Array.new(total) { [0.0, 0.0] }
        each_tuple(glyph, total) do |scalar, point_numbers, x_deltas, y_deltas|
          tuple_deltas = Array.new(total)
          point_numbers.each_with_index do |point, index|
            tuple_deltas[point] = [x_deltas[index], y_deltas[index]] if point < total
          end
          interpolate_untouched(tuple_deltas, end_points, points) if end_points && point_numbers.size < total
          tuple_deltas.each_with_index do |delta, point|
            next unless delta

            deltas[point][0] += scalar * delta[0]
            deltas[point][1] += scalar * delta[1]
          end
        end
        deltas
      end

      def each_tuple(glyph, total)
        return unless @gvar

        data = glyph_variation_data(glyph)
        return if data.bytesize < 4

        count_and_flags, data_offset = data.unpack("n2")
        position = 4
        # Each variation's header is read, whether it applies here or not.
        count_points(TUPLE_HEADER_POINTS * (count_and_flags & TUPLE_COUNT_MASK))
        tuples = Array.new(count_and_flags & TUPLE_COUNT_MASK) do
          size, index = data.unpack("@#{position} n2")
          position += 4
          peaks = if index.anybits?(EMBEDDED_PEAK_TUPLE)
            read_tuple(data, position).tap { position += @axes.size * 2 }
          else
            @shared_tuples[index & TUPLE_INDEX_MASK] || raise(Error, "shared tuple #{index & TUPLE_INDEX_MASK} missing")
          end
          starts = ends = nil
          if index.anybits?(INTERMEDIATE_REGION)
            starts = read_tuple(data, position)
            ends = read_tuple(data, position + (@axes.size * 2))
            position += @axes.size * 4
          end
          shared_index = index & TUPLE_INDEX_MASK if index.nobits?(EMBEDDED_PEAK_TUPLE | INTERMEDIATE_REGION)
          [size, peaks, starts, ends, index.anybits?(PRIVATE_POINT_NUMBERS), shared_index]
        end
        position = data_offset
        shared_points, position = read_point_numbers(data, position, total) if count_and_flags.anybits?(SHARED_POINT_NUMBERS)
        tuples.each do |size, peaks, starts, ends, private_points, shared_index|
          tuple_data = data.byteslice(position, size) || "".b
          position += size
          tuple_scalar = shared_index ? (@scalar_by_shared_tuple[shared_index] ||= scalar(peaks, nil, nil)) : scalar(peaks, starts, ends)
          next if tuple_scalar.zero?

          point_numbers, tuple_position = private_points ? read_point_numbers(tuple_data, 0, total) : [shared_points || (0...total).to_a, 0]
          # Each variation walks its points and the glyph's: shared point numbers, read once, may name more.
          count_points([total, point_numbers.size].max)
          x_deltas, tuple_position = read_deltas(tuple_data, tuple_position, point_numbers.size)
          y_deltas, = read_deltas(tuple_data, tuple_position, point_numbers.size)
          yield tuple_scalar, point_numbers, x_deltas, y_deltas
        end
      end

      def read_tuple(data, position)
        values = data.unpack("@#{position} s>#{@axes.size}")
        raise Error, "tuple truncated" if values.any?(nil)

        values.map { _1 / F2DOT14 }
      end

      def glyph_variation_data(glyph)
        offsets = @glyph_variation_offsets
        @gvar.byteslice(offsets[glyph], offsets[glyph + 1] - offsets[glyph]) || "".b
      end

      # Each glyph's variation data offsets, then the peaks variations share.
      def read_gvar_header
        axis_count, shared_count, shared_offset, glyph_count, flags, data_offset = @gvar.unpack("@4 n2 N n2 N")
        raise Error, "Malformed font: its gvar table varies #{axis_count} axes, its fvar declares #{@axes.size}" unless axis_count == @axes.size
        raise Error, "Malformed font: its gvar table holds #{glyph_count} glyphs, the font #{@file.glyph_count}" unless glyph_count == @file.glyph_count

        offsets = flags.anybits?(1) ? @gvar.unpack("@20 N#{glyph_count + 1}") : @gvar.unpack("@20 n#{glyph_count + 1}").map { _1 * 2 }
        raise Error, "Malformed font: its gvar offsets run past the table" if offsets.any?(nil)
        raise Error, "Malformed font: its gvar offsets are out of order" unless offsets.each_cons(2).all? { |first, last| first <= last }
        raise Error, "Malformed font: its gvar shared tuples run past the table" if shared_offset + (shared_count * axis_count * 2) > @gvar.bytesize

        shared_tuples = Array.new(shared_count) { |index| read_tuple(@gvar, shared_offset + (index * axis_count * 2)) }
        [offsets.map { _1 + data_offset }, shared_tuples]
      end

      # Packed point numbers: a count, then runs of increments, bytes or words. A count of 0 means every point.
      def read_point_numbers(data, position, total)
        count = data.getbyte(position) or raise Error, "point numbers truncated"
        position += 1
        return [(0...total).to_a, position] if count.zero?

        if count.anybits?(0x80)
          count = ((count & 0x7F) << 8) | (data.getbyte(position) || raise(Error, "point numbers truncated"))
          position += 1
        end
        points = []
        point = 0
        while points.size < count
          control = data.getbyte(position) or raise Error, "point numbers truncated"
          position += 1
          ((control & 0x7F) + 1).times do
            if control.anybits?(POINTS_ARE_WORDS)
              point += data.unpack1("@#{position} n") || raise(Error, "point numbers truncated")
              position += 2
            else
              point += data.getbyte(position) || raise(Error, "point numbers truncated")
              position += 1
            end
            points << point
          end
        end
        [points.first(count), position]
      end

      # Packed deltas: runs of zeros, bytes, words or longs.
      def read_deltas(data, position, count)
        deltas = []
        while deltas.size < count
          control = data.getbyte(position) or raise Error, "deltas truncated"
          position += 1
          run = (control & 0x3F) + 1
          case control & 0xC0
          when DELTAS_ARE_ZERO
            deltas.fill(0, deltas.size, run)
          when DELTAS_ARE_LONGS
            deltas.concat(data.unpack("@#{position} l>#{run}"))
            position += run * 4
          when DELTAS_ARE_WORDS
            deltas.concat(data.unpack("@#{position} s>#{run}"))
            position += run * 2
          else
            deltas.concat(data.unpack("@#{position} c#{run}"))
            position += run
          end
          raise Error, "deltas truncated" if deltas.last.nil?
        end
        [deltas.first(count), position]
      end

      # Points a variation leaves out move with their neighbours on the contour: interpolated between the two
      # nearest points it moves when between them, shifted like the nearest one otherwise. One walk per contour, from
      # each moved point to the next, around.
      def interpolate_untouched(tuple_deltas, end_points, points)
        start = 0
        end_points.each do |finish|
          touched = (start..finish).select { tuple_deltas[_1] }
          if touched.size == 1
            (start..finish).each { tuple_deltas[_1] ||= tuple_deltas[touched.first] }
          elsif touched.size > 1
            touched.each_with_index do |previous, index|
              following = touched[(index + 1) % touched.size]
              point = (previous == finish) ? start : previous + 1
              until point == following
                tuple_deltas[point] = Array.new(2) { |axis| interpolate(points, tuple_deltas, point, previous, following, axis) }
                point = (point == finish) ? start : point + 1
              end
            end
          end
          start = finish + 1
        end
      end

      def interpolate(points, tuple_deltas, point, previous, following, axis)
        position = points[point][axis]
        first, last = points[previous][axis], points[following][axis]
        first_delta, last_delta = tuple_deltas[previous][axis], tuple_deltas[following][axis]
        if first == last
          return (first_delta == last_delta) ? first_delta : 0
        end

        first, last, first_delta, last_delta = last, first, last_delta, first_delta if first > last
        if position <= first then first_delta
        elsif position >= last then last_delta
        else first_delta + ((last_delta - first_delta) * (position - first) / (last - first).to_f)
        end
      end

      def hvar_advance_widths(default_widths)
        store_offset, mapping_offset = @hvar.unpack("@4 N2")
        store = item_variation_store(store_offset)
        default_widths.each_with_index.map do |width, glyph|
          outer, inner = mapping_offset.zero? ? [0, glyph] : delta_set_index(mapping_offset, glyph)
          [(width + store.call(outer, inner) + 0.5).floor, 0].max
        end
      end

      def delta_set_index(offset, glyph)
        @delta_set_map ||= begin
          format, entry_format = @hvar.unpack("@#{offset} C2")
          count, entries_offset = (format == 1) ? [@hvar.unpack1("@#{offset + 2} N"), offset + 6] : [@hvar.unpack1("@#{offset + 2} n"), offset + 4]
          raise Error, "Malformed font: its HVAR map is empty" if count.to_i.zero?

          entry_size = ((entry_format >> 4) & 0x03) + 1
          inner_bits = (entry_format & 0x0F) + 1
          {count:, entries_offset:, entry_size:, inner_bits:}
        end
        map = @delta_set_map
        entry_offset = map[:entries_offset] + ([glyph, map[:count] - 1].min * map[:entry_size])
        bytes = @hvar.byteslice(entry_offset, map[:entry_size])
        raise Error, "Malformed font: its HVAR map runs past the table" unless bytes&.bytesize == map[:entry_size]

        entry = bytes.bytes.reduce(0) { |value, byte| (value << 8) | byte }
        [entry >> map[:inner_bits], entry & ((1 << map[:inner_bits]) - 1)]
      end

      # An ItemVariationStore: the delta of each item, summed over the regions that apply here.
      def item_variation_store(offset)
        _format, regions_offset, data_count = @hvar.unpack("@#{offset} n N n")
        data_offsets = @hvar.unpack("@#{offset + 8} N#{data_count}")
        raise Error, "Malformed font: its HVAR store runs past the table" if data_offsets.any?(nil)

        region_scalars = variation_region_scalars(offset + regions_offset)
        delta_by_item = {}
        lambda do |outer, inner|
          data_offset = data_offsets[outer]
          next 0.0 unless data_offset

          item = ((offset + data_offset) << 16) | inner
          delta_by_item.fetch(item) { delta_by_item[item] = item_delta(offset + data_offset, inner, region_scalars) }
        end
      end

      def variation_region_scalars(offset)
        axis_count, region_count = @hvar.unpack("@#{offset} n2")
        raise Error, "Malformed font: its HVAR regions vary #{axis_count} axes, its fvar declares #{@axes.size}" unless axis_count == @axes.size

        Array.new(region_count) do |region|
          values = @hvar.unpack("@#{offset + 4 + (region * axis_count * 6)} s>#{axis_count * 3}")
          raise Error, "Malformed font: its HVAR regions run past the table" if values.any?(nil)

          starts, peaks, ends = values.map { _1 / F2DOT14 }.each_slice(3).to_a.transpose
          scalar(peaks, starts, ends)
        end
      end

      def item_delta(offset, inner, region_scalars)
        item_count, region_indices, row_size, directive = item_variation_data(offset, region_scalars.size)
        return 0.0 if inner >= item_count

        count_hvar_values(region_indices.size)
        deltas = @hvar.unpack("@#{offset + 6 + (region_indices.size * 2) + (inner * row_size)} #{directive}")
        raise Error, "Malformed font: its HVAR deltas run past the table" if deltas.any?(nil)

        deltas.zip(region_indices).sum { |delta, region| delta * region_scalars[region] }
      end

      # An ItemVariationData's header, read once: its item count, the regions its columns refer to, and how to read a
      # row of deltas, words (or longs) first.
      def item_variation_data(offset, region_count_in_list)
        (@item_variation_data_by_offset ||= {})[offset] ||= begin
          item_count, word_count, region_count = @hvar.unpack("@#{offset} n3")
          long = word_count.to_i.anybits?(0x8000)
          word_count &= 0x7FFF
          raise Error, "Malformed font: its HVAR deltas have #{word_count} word columns of #{region_count}" if word_count > region_count

          count_hvar_values(region_count)
          region_indices = @hvar.unpack("@#{offset + 6} n#{region_count}")
          raise Error, "Malformed font: its HVAR deltas name a region its list lacks" unless region_indices.all? { _1&.< region_count_in_list }

          row_size = long ? (word_count * 4) + ((region_count - word_count) * 2) : (word_count * 2) + (region_count - word_count)
          directive = long ? "l>#{word_count} s>#{region_count - word_count}" : "s>#{word_count} c#{region_count - word_count}"
          [item_count, region_indices, row_size, directive]
        end
      end

      def count_points(count)
        @points_moved += count
        raise Error, "its glyphs read and move more than #{@maximum_points_moved} points in all" if @points_moved > @maximum_points_moved
      end

      def count_hvar_values(count)
        @hvar_values_read += count
        raise Error, "Malformed font: its HVAR table has more than #{MAXIMUM_HVAR_VALUES_READ} deltas and regions to read" if @hvar_values_read > MAXIMUM_HVAR_VALUES_READ
      end
    end
  end
end
