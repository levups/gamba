# frozen_string_literal: true

module Gamba
  module TrueType
    # WOFF 2.0 (W3C, 2024): an sfnt font whose tables are compressed together with Brotli, glyf, loca and hmtx
    # possibly transformed to compress better, read back into the TrueType or OpenType font it holds. Brotli comes
    # from the brotli gem, which Gamba does not depend on: it is loaded when a WOFF 2 font is first read.
    class Woff2
      HEADER_SIZE = 48
      # Table directory tags by index (WOFF 2.0, "Table Directory"); index 63 means the tag follows in full.
      KNOWN_TAGS = [
        "cmap", "head", "hhea", "hmtx", "maxp", "name", "OS/2", "post", "cvt ", "fpgm", "glyf", "loca", "prep",
        "CFF ", "VORG", "EBDT", "EBLC", "gasp", "hdmx", "kern", "LTSH", "PCLT", "VDMX", "vhea", "vmtx", "BASE",
        "GDEF", "GPOS", "GSUB", "EBSC", "JSTF", "MATH", "CBDT", "CBLC", "COLR", "CPAL", "SVG ", "sbix", "acnt",
        "avar", "bdat", "bloc", "bsln", "cvar", "fdsc", "feat", "fmtx", "fvar", "gvar", "hsty", "just", "lcar",
        "mort", "morx", "opbd", "prop", "trak", "Zapf", "Silf", "Glat", "Gloc", "Feat", "Sill"
      ].map(&:b).freeze
      EXPLICIT_TAG = 63
      # For glyf and loca, transform version 3 is none; for every other table, 0 is none.
      NULL_GLYF_TRANSFORM = 3
      HMTX_TRANSFORM = 1
      TRANSFORMED_TABLES = %w[glyf loca hmtx].freeze
      COLLECTION_FLAVOR = "ttcf".unpack1("N")
      # Brotli turns a few bytes into megabytes: it unpacks 64 KiB at a time, stopping past the declared size.
      BROTLI_CHUNK_BYTES = 64 * 1024
      # The reference decoder's limit: real fonts unpack to at most about 20 times their WOFF 2 file.
      MAXIMUM_COMPRESSION_RATIO = 100
      # Rebuilding glyf costs about 0.7 µs per point without YJIT (one flags byte each), and as much per contour or
      # component: up to 3 of them per byte of the file, at least 1 million, so a crafted font takes at most about
      # 2 µs per byte of its file, and 0.7 s under 330 KB. Real fonts hold under 1 per byte: AppleMyungjo, 3.4
      # million points, 0.66; gkai00mp, 1.4 million, 0.74.
      GLYF_WORK_PER_FILE_BYTE = 3
      MINIMUM_GLYF_WORK = 1_000_000
      # The smallest component: flags, glyph index and two byte arguments.
      MINIMUM_COMPONENT_BYTES = 6
      # The seven streams of a transformed glyf table, in the order of their sizes in its header.
      GLYF_STREAMS = %i[contour_counts point_counts flags glyphs composites bounding_boxes instructions].freeze
      OVERLAP_SIMPLE_BITMAP = 0x0001
      # Simple glyph flags (OpenType 'glyf' table).
      ON_CURVE_POINT = 0x01
      X_SHORT_VECTOR = 0x02
      Y_SHORT_VECTOR = 0x04
      REPEAT_FLAG = 0x08
      X_IS_SAME_OR_POSITIVE = 0x10
      Y_IS_SAME_OR_POSITIVE = 0x20
      OVERLAP_SIMPLE = 0x40
      WE_HAVE_INSTRUCTIONS = 0x0100
      MAXIMUM_REPEAT_COUNT = 255

      # The bytes of one WOFF 2 stream, read in order: reading past its end raises.
      class Stream
        attr_reader :position

        def initialize(bytes, name)
          @bytes = bytes
          @name = name
          @position = 0
        end

        def uint8
          raise Error, "Malformed font: its WOFF 2 #{@name} ends early" if @position >= @bytes.bytesize

          @position += 1
          @bytes.getbyte(@position - 1)
        end

        def uint16
          bytes(2).unpack1("n")
        end

        def int16
          bytes(2).unpack1("s>")
        end

        def bytes(count)
          raise Error, "Malformed font: its WOFF 2 #{@name} ends early" if count > @bytes.bytesize - @position

          @position += count
          @bytes.byteslice(@position - count, count)
        end

        # UIntBase128: at most five bytes, no leading zero, within 32 bits.
        def base128
          value = 0
          5.times do |index|
            byte = uint8
            raise Error, "Malformed font: a WOFF 2 number starts with a zero" if index.zero? && byte == 0x80
            raise Error, "Malformed font: a WOFF 2 number exceeds 32 bits" unless (value & 0xFE000000).zero?

            value = (value << 7) | (byte & 0x7F)
            return value if byte < 0x80
          end
          raise Error, "Malformed font: a WOFF 2 number runs past five bytes"
        end

        # 255UInt16: a byte, or 253 then two bytes, or 255 and 254 then one byte above 253 and 506.
        def uint255
          case (code = uint8)
          when 253 then uint16
          when 254 then uint8 + 506
          when 255 then uint8 + 253
          else code
          end
        end
      end

      Entry = Data.define(:tag, :transform_version, :original_length, :stream_length)

      # Decoding a crafted font may take hundreds of megabytes: one at a time in the process, so that threads cannot
      # add them up. TrueType and OpenType parsing stays parallel.
      DECODE_LOCK = Mutex.new

      # The sfnt bytes of a WOFF 2 font.
      def self.decode(bytes)
        DECODE_LOCK.synchronize { new(bytes).sfnt }
      end

      def initialize(bytes)
        @bytes = bytes
      end

      def sfnt
        raise Error, "Malformed font: a WOFF 2 header is 48 bytes" if @bytes.bytesize < HEADER_SIZE

        flavor, length, table_count, _reserved, _sfnt_size, compressed_size = @bytes.unpack("@4 N N n n N N")
        raise Error, "Malformed font: the WOFF 2 length is #{length}, the file #{@bytes.bytesize} bytes" unless length == @bytes.bytesize
        raise Error, "WOFF 2 font collections are not supported: convert the collection to TTC" if flavor == COLLECTION_FLAVOR

        directory = Stream.new(@bytes.byteslice(HEADER_SIZE..), "table directory")
        entries = Array.new(table_count) { read_entry(directory) }
        validate_entries!(entries)
        compressed_offset = HEADER_SIZE + directory.position
        validate_layout!(compressed_offset, compressed_size)

        decompressor = brotli_decompressor
        unpacked = Stream.new(decompress(decompressor, @bytes.byteslice(compressed_offset, compressed_size), entries.sum(&:stream_length)), "font data")
        table_by_tag = entries.to_h { |entry| [entry.tag, unpacked.bytes(entry.stream_length)] }
        reconstruct_glyf(entries.to_h { |entry| [entry.tag, entry] }, table_by_tag)
        Subset.assemble(table_by_tag, sfnt_version: flavor)
      end

      private

      def read_entry(directory)
        flags = directory.uint8
        tag = ((flags & EXPLICIT_TAG) == EXPLICIT_TAG) ? directory.bytes(4) : KNOWN_TAGS[flags & EXPLICIT_TAG]
        transform_version = flags >> 6
        original_length = directory.base128
        transformed = (tag == "glyf" || tag == "loca") ? transform_version != NULL_GLYF_TRANSFORM : !transform_version.zero?
        Entry.new(tag:, transform_version: transformed ? transform_version : nil, original_length:, stream_length: transformed ? directory.base128 : original_length)
      end

      def validate_entries!(entries)
        by_tag = entries.to_h { |entry| [entry.tag, entry] }
        raise Error, "Malformed font: its WOFF 2 directory names a table twice" unless by_tag.size == entries.size
        Woff.validate_head!(by_tag["head"]&.original_length)
        raise Error, "Malformed font: its WOFF 2 font holds glyf without loca, or loca without glyf" unless by_tag.key?("glyf") == by_tag.key?("loca")

        glyf, loca, hmtx = by_tag.values_at("glyf", "loca", "hmtx")
        raise Error, "Malformed font: its WOFF 2 glyf and loca are not transformed alike" unless glyf&.transform_version == loca&.transform_version
        raise Error, "Malformed font: its WOFF 2 glyf transform is unknown" unless [nil, 0].include?(glyf&.transform_version)
        raise Error, "Malformed font: its transformed WOFF 2 loca table is not empty" if loca&.transform_version && !loca.stream_length.zero?
        raise Error, "Malformed font: its WOFF 2 hmtx is transformed without glyf" if hmtx&.transform_version && !glyf&.transform_version
        raise Error, "Malformed font: its WOFF 2 hmtx transform is unknown" if hmtx&.transform_version && hmtx.transform_version != HMTX_TRANSFORM

        unknown = entries.find { |entry| entry.transform_version && !TRANSFORMED_TABLES.include?(entry.tag) }
        raise Error, "Malformed font: its WOFF 2 #{unknown.tag} table has an unknown transform" if unknown

        size = entries.sum(&:stream_length)
        raise Error, "Malformed font: the WOFF 2 tables unpack to #{size} bytes, more than #{Woff::MAXIMUM_SFNT_SIZE}" if size > Woff::MAXIMUM_SFNT_SIZE
        raise Error, "Malformed font: the WOFF 2 tables unpack to #{size} bytes, over #{MAXIMUM_COMPRESSION_RATIO} times the file" if size > MAXIMUM_COMPRESSION_RATIO * @bytes.bytesize
      end

      # The compressed data padded to 4 bytes, then the metadata and private blocks when present, each padded but
      # the last, make up the file: anything else is refused, with woff2_decompress's own checks.
      def validate_layout!(compressed_offset, compressed_size)
        meta_offset, meta_length, _meta_original_length, private_offset, private_length = @bytes.unpack("@28 N5")
        position = round4(compressed_offset + compressed_size)
        raise Error, "Malformed font: its WOFF 2 font data runs past the file" if position > @bytes.bytesize

        [["metadata", meta_offset, meta_length], ["private data", private_offset, private_length]].each do |name, offset, length|
          next if offset.zero?
          raise Error, "Malformed font: its WOFF 2 #{name} runs past the file" if offset >= @bytes.bytesize || length > @bytes.bytesize - offset
          raise Error, "Malformed font: its WOFF 2 #{name} does not follow what comes before it" unless offset == position

          position = round4(offset + length)
        end
        raise Error, "Malformed font: its WOFF 2 file ends #{@bytes.bytesize - position} bytes after its data" unless position == round4(@bytes.bytesize)
      end

      def round4(offset)
        (offset + 3) & ~3
      end

      # Fed 64 KiB at a time: the brotli gem copies the input it has not read whenever it stops at the output limit,
      # which on a whole large stream is quadratic. Unpacked 64 KiB at a time, stopping past the declared size.
      def decompress(decompressor, compressed, size)
        output = +"".b
        position = 0
        until decompressor.finished?
          input = "".b
          if decompressor.can_accept_more_data
            raise Error, "Malformed font: its WOFF 2 font data ends early" if position >= compressed.bytesize

            input = compressed.byteslice(position, BROTLI_CHUNK_BYTES)
            position += input.bytesize
          end
          output << decompressor.process(input, output_buffer_limit: BROTLI_CHUNK_BYTES)
          raise Error, "Malformed font: its WOFF 2 font data unpacks past its #{size} bytes" if output.bytesize > size
        end
        raise Error, "Malformed font: its WOFF 2 font data unpacks to #{output.bytesize} bytes, not #{size}" unless output.bytesize == size
        raise Error, "Malformed font: its WOFF 2 font data goes on past its Brotli stream" unless position == compressed.bytesize && decompressor.unused_data.empty?

        output
      rescue Brotli::Error => exception
        raise Error, "Malformed font: its WOFF 2 font data does not unpack (#{exception.message})"
      end

      def brotli_decompressor
        require "brotli"
        raise LoadError, "brotli 0.8 or later" unless defined?(Brotli::Decompressor)

        Brotli::Decompressor.new
      rescue LoadError
        raise Error, "WOFF 2 fonts need the brotli gem (0.8 or later): add it to your Gemfile, or convert the font to TTF, OTF or WOFF"
      end

      def reconstruct_glyf(entry_by_tag, table_by_tag)
        return unless entry_by_tag["glyf"]&.transform_version

        glyphs = GlyfReconstruction.new(table_by_tag["glyf"], file_size: @bytes.bytesize)
        maxp = table_by_tag["maxp"]
        raise Error, "Malformed font: no maxp table" unless maxp
        raise Error, "Malformed font: its maxp table is too short" if maxp.bytesize < File::MINIMUM_TABLE_SIZES["maxp"]
        raise Error, "Malformed font: its WOFF 2 glyf and maxp count different glyphs" unless maxp.unpack1("@4 n") == glyphs.glyph_count

        loca_length = (glyphs.long_offsets? ? 4 : 2) * (glyphs.glyph_count + 1)
        raise Error, "Malformed font: its WOFF 2 loca should hold #{loca_length} bytes" unless entry_by_tag["loca"].original_length == loca_length

        table_by_tag["glyf"], table_by_tag["loca"] = glyphs.glyf_and_loca
        table_by_tag["hmtx"] = horizontal_metrics(table_by_tag["hmtx"], table_by_tag["hhea"], glyphs) if entry_by_tag["hmtx"]&.transform_version
      end

      # The transformed hmtx leaves out the left side bearings that equal their glyph's xMin.
      def horizontal_metrics(transformed, hhea, glyphs)
        raise Error, "Malformed font: no hhea table" unless hhea
        raise Error, "Malformed font: its hhea table is too short" if hhea.bytesize < File::MINIMUM_TABLE_SIZES["hhea"]

        metric_count = hhea.unpack1("@34 n")
        raise Error, "Malformed font: its hhea counts #{metric_count} metrics for #{glyphs.glyph_count} glyphs" unless metric_count.between?(1, glyphs.glyph_count)

        stream = Stream.new(transformed, "hmtx")
        flags = stream.uint8
        raise Error, "Malformed font: its WOFF 2 hmtx flags are #{flags}" unless (flags & 0xFC).zero? && !(flags & 0x03).zero?

        advances = stream.bytes(2 * metric_count).unpack("n*")
        x_mins = glyphs.x_mins
        proportional = (flags & 0x01).zero? ? stream.bytes(2 * metric_count).unpack("s>*") : x_mins.first(metric_count)
        monospaced = (flags & 0x02).zero? ? stream.bytes(2 * (glyphs.glyph_count - metric_count)).unpack("s>*") : x_mins.drop(metric_count)
        metrics = advances.zip(proportional)
        metrics.flatten!
        metrics.concat(monospaced).pack("n*")
      end

      # The glyf and loca tables of a transformed glyf (WOFF 2.0, "Transformed glyf table format"), each glyph written
      # as the reference decoder writes it, so that decoding gives the same bytes as Google's woff2_decompress.
      class GlyfReconstruction
        attr_reader :glyph_count, :x_mins

        def initialize(transformed, file_size:)
          header = Stream.new(transformed, "glyf header")
          _version = header.uint16
          @option_flags = header.uint16
          @glyph_count = header.uint16
          @index_format = header.uint16
          sizes = GLYF_STREAMS.map { header.bytes(4).unpack1("N") }
          size_by_stream = GLYF_STREAMS.zip(sizes).to_h
          # At most one point per flags byte, one contour per point counts byte, one component per 6 bytes.
          work = size_by_stream[:flags] + size_by_stream[:point_counts] + (size_by_stream[:composites] / MINIMUM_COMPONENT_BYTES)
          limit = [MINIMUM_GLYF_WORK, GLYF_WORK_PER_FILE_BYTE * file_size].max
          raise Error, "The WOFF 2 font exceeds Gamba's decoding limits: its glyphs hold up to #{work} points, contours and components, more than #{limit} for a file of #{file_size} bytes" if work > limit

          body = Stream.new(transformed.byteslice(header.position..), "glyf")
          @streams = GLYF_STREAMS.zip(sizes).to_h { |name, size| [name, Stream.new(body.bytes(size), "glyf #{name.to_s.tr("_", " ")}")] }
          bitmap_size = 4 * ((@glyph_count + 31) / 32)
          @bounding_box_bitmap = @streams[:bounding_boxes].bytes(bitmap_size)
          @overlap_bitmap = body.bytes((@glyph_count + 7) / 8) unless (@option_flags & OVERLAP_SIMPLE_BITMAP).zero?
          @x_mins = Array.new(@glyph_count, 0)
        end

        def long_offsets?
          !@index_format.zero?
        end

        def glyf_and_loca
          glyf = +"".b
          offsets = Array.new(@glyph_count) do |glyph|
            offset = glyf.bytesize
            record = glyph_record(glyph)
            glyf << record << ("\x00" * ((4 - (record.bytesize % 4)) % 4))
            raise Error, "Malformed font: its WOFF 2 glyphs unpack past #{Woff::MAXIMUM_SFNT_SIZE} bytes" if glyf.bytesize > Woff::MAXIMUM_SFNT_SIZE

            offset
          end
          offsets << glyf.bytesize
          loca =
            if long_offsets? then offsets.pack("N*")
            elsif offsets.last <= 0x1FFFE then offsets.map { |offset| offset / 2 }.pack("n*")
            else raise Error, "Malformed font: its WOFF 2 glyphs outgrow short loca offsets"
            end
          [glyf, loca]
        end

        private

        def glyph_record(glyph)
          contour_count = @streams[:contour_counts].int16
          bounding_box = bit?(@bounding_box_bitmap, glyph) ? @streams[:bounding_boxes].bytes(8) : nil
          return "".b if contour_count.zero? && bounding_box.nil?

          record =
            if contour_count == -1 then composite_glyph(bounding_box)
            elsif contour_count.positive? then simple_glyph(contour_count, bounding_box, @overlap_bitmap && bit?(@overlap_bitmap, glyph))
            else raise Error, "Malformed font: WOFF 2 glyph #{glyph} has #{contour_count} contours and #{bounding_box ? "a" : "no"} bounding box"
            end
          @x_mins[glyph] = record.unpack1("@2 s>")
          record
        end

        def bit?(bitmap, index)
          !(bitmap.getbyte(index >> 3) & (0x80 >> (index & 7))).zero?
        end

        def composite_glyph(bounding_box)
          raise Error, "Malformed font: a WOFF 2 composite glyph has no bounding box" unless bounding_box

          composites = @streams[:composites]
          record = [-1].pack("s>") + bounding_box
          instructions = false
          flags = Subset::MORE_COMPONENTS
          until (flags & Subset::MORE_COMPONENTS).zero?
            flag_bytes = composites.bytes(2)
            flags = flag_bytes.unpack1("n")
            instructions ||= !(flags & WE_HAVE_INSTRUCTIONS).zero?
            record << flag_bytes << composites.bytes(2 + component_argument_size(flags))
          end
          return record unless instructions

          instruction_length = @streams[:glyphs].uint255
          record << [instruction_length].pack("n") << @streams[:instructions].bytes(instruction_length)
        end

        def component_argument_size(flags)
          size = (flags & Subset::ARGUMENTS_ARE_WORDS).zero? ? 2 : 4
          if !(flags & Subset::HAS_SCALE).zero? then size + 2
          elsif !(flags & Subset::HAS_X_AND_Y_SCALE).zero? then size + 4
          elsif !(flags & Subset::HAS_TWO_BY_TWO).zero? then size + 8
          else size
          end
        end

        def simple_glyph(contour_count, bounding_box, overlap)
          point_counts = Array.new(contour_count) { @streams[:point_counts].uint255 }
          end_points = point_counts.each_with_object([]) { |count, ends| ends << ((ends.last || -1) + count) }
          raise Error, "Malformed font: a WOFF 2 glyph has more than 65,536 points" if end_points.last > 0xFFFF

          points, computed_bounding_box = encoded_points(@streams[:flags].bytes(end_points.last + 1), overlap)
          instruction_length = @streams[:glyphs].uint255
          instructions = @streams[:instructions].bytes(instruction_length)
          [contour_count].pack("s>") + (bounding_box || computed_bounding_box) + end_points.pack("n*") + [instruction_length].pack("n") + instructions + points
        end

        # Each point's flag byte gives its curve bit and how many bytes of the glyph stream hold its x and y offsets,
        # written back as glyf flags with repeats, then x and y offsets, packed as woff2_decompress packs them. Returns
        # them with the bounding box of the points.
        def encoded_points(point_flags, overlap)
          glyphs = @streams[:glyphs]
          flags = []
          x_bytes = +"".b
          y_bytes = +"".b
          x = y = 0
          x_minimum = y_minimum = x_maximum = y_maximum = nil
          last_flag = nil
          repeat_count = 0
          point_flags.each_byte.with_index do |point_flag, index|
            delta_x, delta_y = triplet(point_flag & 0x7F, glyphs)
            flag = (point_flag < 0x80) ? ON_CURVE_POINT : 0
            flag |= OVERLAP_SIMPLE if overlap && index.zero?
            flag |= coordinate_flag(delta_x, x_bytes, X_SHORT_VECTOR, X_IS_SAME_OR_POSITIVE)
            flag |= coordinate_flag(delta_y, y_bytes, Y_SHORT_VECTOR, Y_IS_SAME_OR_POSITIVE)
            if flag == last_flag && repeat_count != MAXIMUM_REPEAT_COUNT
              flags[-1] |= REPEAT_FLAG if repeat_count.zero?
              repeat_count += 1
            else
              flags << repeat_count unless repeat_count.zero?
              flags << flag
              repeat_count = 0
            end
            last_flag = flag
            x += delta_x
            y += delta_y
            x_minimum = x if x_minimum.nil? || x < x_minimum
            x_maximum = x if x_maximum.nil? || x > x_maximum
            y_minimum = y if y_minimum.nil? || y < y_minimum
            y_maximum = y if y_maximum.nil? || y > y_maximum
          end
          flags << repeat_count unless repeat_count.zero?
          [flags.pack("C*") << x_bytes << y_bytes, [x_minimum || 0, y_minimum || 0, x_maximum || 0, y_maximum || 0].pack("s>4")]
        end

        def triplet(flag, glyphs)
          if flag < 10
            [0, signed(flag, ((flag & 14) << 7) + glyphs.uint8)]
          elsif flag < 20
            [signed(flag, (((flag - 10) & 14) << 7) + glyphs.uint8), 0]
          elsif flag < 84
            byte = glyphs.uint8
            [signed(flag, 1 + ((flag - 20) & 0x30) + (byte >> 4)), signed(flag >> 1, 1 + (((flag - 20) & 0x0C) << 2) + (byte & 0x0F))]
          elsif flag < 120
            first = glyphs.uint8
            second = glyphs.uint8
            [signed(flag, 1 + (((flag - 84) / 12) << 8) + first), signed(flag >> 1, 1 + ((((flag - 84) % 12) >> 2) << 8) + second)]
          elsif flag < 124
            first = glyphs.uint8
            second = glyphs.uint8
            [signed(flag, (first << 4) + (second >> 4)), signed(flag >> 1, ((second & 0x0F) << 8) + glyphs.uint8)]
          else
            [signed(flag, glyphs.uint16), signed(flag >> 1, glyphs.uint16)]
          end
        end

        def signed(flag, value)
          flag.odd? ? value : -value
        end

        def coordinate_flag(delta, bytes, short_flag, same_or_positive_flag)
          if delta.zero?
            same_or_positive_flag
          elsif delta > -256 && delta < 256
            bytes << delta.abs
            short_flag | (delta.positive? ? same_or_positive_flag : 0)
          else
            bytes << [delta].pack("s>")
            0
          end
        end
      end
    end
  end
end
