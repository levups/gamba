# frozen_string_literal: true

require "strscan"
require "zlib"

module Gamba
  module PDF
    module Core
      # Reads a PDF written by someone else, versions 1.0 to 1.7 and 2.0: xref tables and cross-reference streams,
      # object streams, incremental updates (ISO 32000-1 §7.5). Objects are parsed when first asked for. When the
      # cross-reference data is missing or points to the wrong bytes, the reader rebuilds it by scanning the file, as
      # viewers do. Streams keep their encoded bytes: only object and cross-reference streams are decoded.
      class Reader
        Ref = Data.define(:number, :generation)
        Stream = Data.define(:dictionary, :data)

        WHITESPACE = /(?:[\x00\t\n\f\r ]+|%[^\r\n]*)*/n
        NAME_BODY = %r{[^\x00\t\n\f\r ()<>\[\]{}/%]*}n
        NUMBER = /[+-]?(?:\d+\.?\d*|\.\d+)/n
        REFERENCE_TAIL = /[\x00\t\n\f\r ]+(\d+)[\x00\t\n\f\r ]+R(?![^\x00\t\n\f\r ()<>\[\]{}\/%])/n
        REFERENCE_TAIL_ZERO = /[\x00\t\n\f\r ]+0[\x00\t\n\f\r ]+R(?![^\x00\t\n\f\r ()<>\[\]{}\/%])/n
        OBJECT_HEADER = /[\x00\t\n\f\r ]*(\d+)[\x00\t\n\f\r ]+(\d+)[\x00\t\n\f\r ]+obj/n
        # Bytes a keyword ends before (ISO 32000-1 §7.2.2): whitespace and delimiters.
        WHITESPACE_BYTES = "\x00\t\n\f\r ".bytes.freeze
        KEYWORD_END_BYTES = (WHITESPACE_BYTES + "()<>[]{}/%".bytes).freeze
        DIGIT_BYTES = (48..57)
        # Digits of an integer read without a String: 18 always fit in a Fixnum.
        MAX_INTEGER_DIGITS = 18
        STREAM_KEYWORD = /stream(?:\r\n|\n|\r)?/n
        KEYWORD = /[^\x00\t\n\f\r ()<>\[\]{}\/%]+/n
        LITERAL_ESCAPES = {"n" => "\n", "r" => "\r", "t" => "\t", "b" => "\b", "f" => "\f"}.freeze
        INHERITED_PAGE_KEYS = %i[Resources MediaBox CropBox Rotate].freeze
        TYPE_PAGES = Name.new(value: "Pages")
        TYPE_PAGE = Name.new(value: "Page")
        TYPE_OBJECT_STREAM = Name.new(value: "ObjStm")
        FLATE = Name.new(value: "FlateDecode")
        TYPE_CATALOG = Name.new(value: "Catalog")
        # Limits on what a hostile file can make the reader spend. Raised past them, LimitExceeded is never repaired
        # around: the file is refused.
        LimitExceeded = Class.new(Prawn::Errors::MalformedPDF)
        # Arrays and dictionaries inside one another; real files nest a handful of levels, PDFium stops at 64 too.
        MAX_NESTING_DEPTH = 64
        # Objects loading one another: a /Length or an object stream in an object stream. Real files need 3.
        MAX_RESOLUTION_DEPTH = 32
        # Object and cross-reference streams hold dictionaries and offsets, which Flate packs 5 to 10 times: 100 times
        # the whole file, decoded, leaves room for any real one; 256 MiB caps the memory a large file may claim.
        DECODED_BYTES_PER_FILE_BYTE = 100
        MAX_DECODED_BYTES = 256 * 1024 * 1024
        # Bytes parsed, per byte of file or decoded stream: a damaged encrypted file is read about 4 times over (first
        # pass, rebuild, restart once decrypting), objects whose bytes overlap many more.
        SCANS_PER_BYTE = 16
        INFLATE_CHUNK_BYTES = 1024
        # PNG predictor parameters MuPDF accepts (ISO 32000-1 table 8 sets no maximum to /Colors; 32 is the most
        # colorants a colour space has, Annex C).
        PREDICTOR_BITS_PER_COMPONENT = [1, 2, 4, 8, 16].freeze
        PREDICTOR_COLORS = 1..32
        STRAY_DELIMITERS = /(?:[\x00\t\n\f\r ]+|%[^\r\n]*|[)>\]{}])*/n
        STRAY_DELIMITER_START_BYTES = "\x00\t\n\f\r %)>]{}".bytes.to_h { [_1, true] }.freeze

        attr_reader :version, :trailer, :decryption

        def initialize(bytes, password: "")
          @bytes = bytes.b
          @password = password
          @scanner = StringScanner.new(@bytes)
          @objects = {}
          @object_streams = {}
          @references = {}
          @nesting_depth = 0
          @resolution_depth = 0
          @decoded_bytes_left = [@bytes.bytesize * DECODED_BYTES_PER_FILE_BYTE, MAX_DECODED_BYTES].min
          @scanned_bytes_left = @bytes.bytesize * SCANS_PER_BYTE
          raise Prawn::Errors::MalformedPDF, "Not a PDF file: no %PDF- header" unless (header = @bytes.index("%PDF-")) && header < 1024

          @version = specified_version(@bytes.byteslice(header + 5, 3))
          begin
            read_cross_references
            raise Prawn::Errors::MalformedPDF, "The trailer has no /Root" unless @trailer[:Root]
          rescue LimitExceeded
            raise
          rescue Prawn::Errors::MalformedPDF
            rebuild_cross_references
          end
          decrypt_from_now_on if @trailer[:Encrypt] && !@decryption
          catalog_version = resolve(catalog[:Version])
          @version = [@version, specified_version(catalog_version.value)].max if catalog_version.is_a?(Name)
        end

        # Whether the cross-reference data was rebuilt by scanning the file, which an incremental update cannot build on.
        def rebuilt?
          @rebuilt == true
        end

        # The first object number free for an incremental update: past /Size, and past every object found.
        def next_object_number
          [self.class.integer(@trailer[:Size]), (@locations.keys.max || 0) + 1].max
        end

        # A count or a size read from the file: anything but an integer reads as the default.
        def self.integer(value, default = 0)
          value.is_a?(Integer) ? value : default
        end

        def catalog
          catalog = resolve(@trailer[:Root])
          catalog.is_a?(Hash) ? catalog : {}
        end

        def resolve(value)
          value.is_a?(Ref) ? object(value.number) : value
        end

        def object(number)
          return @objects[number] if @objects.key?(number)

          raise LimitExceeded, "Objects nested deeper than #{MAX_RESOLUTION_DEPTH} levels" if @resolution_depth >= MAX_RESOLUTION_DEPTH

          @objects[number] = nil # a reference loop resolves to null instead of recursing forever
          @resolution_depth += 1
          begin
            @objects[number] = load_object(number)
          ensure
            @resolution_depth -= 1
          end
        end

        # Each page with the attributes it inherits from its ancestors (ISO 32000-1 §7.7.3.4): [reference, dictionary].
        def pages
          pages = []
          visited = {}
          pending = [[catalog[:Pages], {}]]
          until pending.empty?
            reference, inherited = pending.pop
            if reference.is_a?(Ref)
              next if visited[reference.number]

              visited[reference.number] = true
            end
            node = resolve(reference)
            next unless node.is_a?(Hash)

            kids = resolve(node[:Kids])
            # A node with kids is an intermediate one, whatever a damaged /Type says, unless it says /Page.
            if node[:Type] == TYPE_PAGES || (kids.is_a?(Array) && node[:Type] != TYPE_PAGE && (node[:Type].nil? || !kids.empty?))
              inherited = inherited.merge(node.slice(*INHERITED_PAGE_KEYS))
              Array(kids).reverse_each { |kid| pending << [kid, inherited] }
            else
              pages << [reference, inherited.merge(node)]
            end
          end
          pages
        end

        # A stream's bytes decoded, Flate being the only filter read, as for object streams: a page's content in
        # several streams is joined this way.
        def decoded(stream)
          decode(stream)
        end

        private

        # A header's or /Version's number as one of the versions that exist, 1.0 to 1.7 and 2.0: a later one reads as
        # 2.0, a 1.x with more digits as its 1.x, and one that is no version at all (0, Infinity) as 1.0, which claims
        # nothing.
        def specified_version(text)
          number = text.to_f
          return 1.0 unless number.finite? && number >= 1.0

          (number.floor(1) > 1.7) ? 2.0 : number.floor(1)
        end

        # Objects read so far were read as stored: forget them, so they are read again and decrypted.
        def decrypt_from_now_on
          encryption = resolve(@trailer[:Encrypt])
          raise Prawn::Errors::MalformedPDF, "The /Encrypt entry is not a dictionary" unless encryption.is_a?(Hash)

          @decryption = Decryption.new(encryption, Array(resolve(@trailer[:ID])).first.to_s.b,
            (@trailer[:Encrypt].number if @trailer[:Encrypt].is_a?(Ref)), @password)
          @objects.clear
          @object_streams.clear
        end

        # The last startxref points to the newest section; each section's /Prev to the one it updates.
        def read_cross_references
          @locations = {}
          startxref = @bytes.rindex("startxref", -1) || raise(Prawn::Errors::MalformedPDF, "No startxref")
          @scanner.pos = startxref + 9
          skip_whitespace
          offset = @scanner.scan(/\d+/n)&.to_i || raise(Prawn::Errors::MalformedPDF, "No offset after startxref")
          visited = {}
          until offset.nil? || visited[offset]
            visited[offset] = true
            section_trailer = read_cross_reference_section(offset)
            @trailer ||= section_trailer
            read_cross_reference_section(section_trailer[:XRefStm]) if section_trailer[:XRefStm].is_a?(Integer)
            offset = section_trailer[:Prev].is_a?(Integer) ? section_trailer[:Prev] : nil
          end
        end

        def read_cross_reference_section(offset)
          raise Prawn::Errors::MalformedPDF, "startxref points outside the file" unless offset.between?(0, @bytes.bytesize - 1)

          @scanner.pos = offset
          skip_whitespace
          return read_cross_reference_table if @scanner.skip(/xref/n)

          number, _, value = parse_indirect_object_at(@scanner.pos)
          raise Prawn::Errors::MalformedPDF, "startxref points to neither a table nor a stream" unless value.is_a?(Stream)

          read_cross_reference_stream(number, value)
        end

        def read_cross_reference_table
          loop do
            skip_whitespace
            break unless (first = @scanner.scan(/\d+/n))

            skip_whitespace
            count = @scanner.scan(/\d+/n).to_i
            first = first.to_i
            count.times do |index|
              skip_whitespace
              @scanner.skip(/(\d+) +(\d+) +([nf])/n) || raise(Prawn::Errors::MalformedPDF, "Truncated xref table")
              # A subsection starting at 1 whose first entry is the free head of the list: the writer meant 0.
              first -= 1 if index.zero? && first == 1 && @scanner[1].to_i.zero? && @scanner[2] == "65535"
              next unless @scanner[3] == "n"

              @locations[first + index] ||= [:offset, @scanner[1].to_i]
            end
          end
          skip_whitespace
          raise Prawn::Errors::MalformedPDF, "No trailer after the xref table" unless @scanner.skip(/trailer/n)

          dictionary = parse_value
          raise Prawn::Errors::MalformedPDF, "The trailer is not a dictionary" unless dictionary.is_a?(Hash)

          dictionary
        end

        # Rows of /W widths: type (default 1), then offset or object stream, then generation or index (§7.5.8.3).
        def read_cross_reference_stream(stream_number, stream)
          dictionary = stream.dictionary
          widths = Array(dictionary[:W]).map { Reader.integer(_1, -1) }
          row_width = widths.sum
          raise Prawn::Errors::MalformedPDF, "Bad /W in a cross-reference stream" unless widths.size == 3 && widths.all? { _1.between?(0, 8) } && row_width.positive?

          rows = decode(stream)
          index = Array(dictionary[:Index] || [0, Reader.integer(dictionary[:Size])]).each_slice(2)
          position = 0
          index.each do |first, count|
            Reader.integer(count).times do |offset|
              break if position + row_width > rows.bytesize

              type = widths[0].zero? ? 1 : field(rows, position, widths[0])
              second = field(rows, position + widths[0], widths[1])
              third = field(rows, position + widths[0] + widths[1], widths[2])
              position += row_width
              number = Reader.integer(first) + offset
              next if @locations.key?(number)

              case type
              when 1 then @locations[number] = [:offset, second]
              when 2 then @locations[number] = [:compressed, second, third]
              end
            end
          end
          @locations[stream_number] ||= [:offset, nil]
          dictionary
        end

        # Each "N G obj" of the file, with the number and where it starts: every "obj" keyword found by index, then its
        # generation and number read backwards, so that no byte is read twice whatever the file holds.
        def each_object_header
          position = 0
          while (keyword = @bytes.index("obj", position))
            position = keyword + 3
            following = @bytes.getbyte(position)
            next unless following.nil? || KEYWORD_END_BYTES.include?(following)

            start = number_before(keyword)
            yield(*start) if start
          end
        end

        # [number, its offset] when whitespace, digits, whitespace and digits come just before the keyword at index,
        # and no digit before those.
        def number_before(index)
          generation_end = skip_back(index, WHITESPACE_BYTES)
          return if generation_end == index

          generation_start = skip_back(generation_end, DIGIT_BYTES)
          return if generation_start == generation_end

          number_end = skip_back(generation_start, WHITESPACE_BYTES)
          return if number_end == generation_start

          number_start = skip_back(number_end, DIGIT_BYTES)
          return if number_start == number_end

          [@bytes.byteslice(number_start, number_end - number_start).to_i, number_start]
        end

        # The index where the run of these bytes ending at index starts.
        def skip_back(index, bytes)
          index -= 1 while index.positive? && bytes.include?(@bytes.getbyte(index - 1))
          index
        end

        def field(bytes, position, width)
          value = 0
          width.times { |index| value = (value << 8) | bytes.getbyte(position + index) }
          value
        end

        # Every "N G obj" in the file, the last one winning as in an incremental update; then the objects packed in
        # object streams, and the trailer from the last trailer dictionary or cross-reference stream holding a /Root.
        def rebuild_cross_references
          @rebuilt = true
          @locations = {}
          @objects.clear
          @object_streams.clear
          @trailer = {}
          each_object_header { |number, offset| @locations[number] = [:offset, offset] }
          position = 0
          while (start = @bytes.index("trailer", position))
            @scanner.pos = start + 7
            dictionary = begin
              parse_top_level_value
            rescue LimitExceeded
              raise
            rescue Prawn::Errors::MalformedPDF
              nil
            end
            @trailer.merge!(dictionary) if dictionary.is_a?(Hash)
            position = start + 7
          end
          @locations.keys.each do |number|
            value = object(number)
            @trailer.merge!(value.dictionary.slice(:Root, :Info, :ID, :Encrypt)) if value.is_a?(Stream) && value.dictionary[:Root]
          end
          # Object streams are encrypted as a whole: they can only be opened once the key is known.
          decrypt_from_now_on if @trailer[:Encrypt] && !@decryption
          @locations.keys.each do |number|
            value = object(number)
            next unless value.is_a?(Stream) && value.dictionary[:Type] == TYPE_OBJECT_STREAM

            header = begin
              object_stream(number)[2]
            rescue LimitExceeded
              raise
            rescue Prawn::Errors::MalformedPDF
              next # a damaged object stream loses its own objects, not the file
            end
            (0...header.size).step(2) { |position| @locations[header[position]] ||= [:compressed, number, position / 2] }
          end
          @trailer[:Root] ||= @locations.keys.find { |number| (catalog = object(number)).is_a?(Hash) && catalog[:Type] == TYPE_CATALOG }&.then { |number| Ref.new(number:, generation: 0) }
          raise Prawn::Errors::MalformedPDF, "No document catalog found" unless @trailer[:Root]
        end

        def load_object(number)
          type, field, index = @locations[number]
          case type
          when :offset
            return nil if field.nil?

            found, generation, value = parse_indirect_object_at(field)
            return @decryption ? @decryption.decrypt(value, number, generation) : value if found == number
            return nil if @rebuilt

            rebuild_cross_references
            object(number)
          when :compressed
            object_from_stream(field, index, number)
          end
        rescue LimitExceeded
          raise
        rescue Prawn::Errors::MalformedPDF
          nil
        end

        def parse_indirect_object_at(offset)
          raise Prawn::Errors::MalformedPDF, "Offset #{offset} is outside the file" unless offset.between?(0, @bytes.bytesize)

          @scanner.pos = offset
          raise Prawn::Errors::MalformedPDF, "No object at offset #{offset}" unless @scanner.skip(OBJECT_HEADER)

          charging_scanned_bytes(offset) do
            number = @scanner[1].to_i
            generation = @scanner[2].to_i
            value = parse_value
            skip_whitespace
            value = Stream.new(dictionary: value, data: stream_data(value)) if value.is_a?(Hash) && @scanner.skip(STREAM_KEYWORD)
            [number, generation, value]
          end
        end

        def parse_top_level_value
          charging_scanned_bytes(@scanner.pos) { parse_value }
        end

        # Offsets may point anywhere, inside one another's bytes: parsing the same bytes over and over is refused.
        def charging_scanned_bytes(start)
          yield
        ensure
          @scanned_bytes_left -= @scanner.pos - start
          raise LimitExceeded, "The file makes the reader parse its bytes over and over" if @scanned_bytes_left.negative?
        end

        # /Length is trusted when "endstream" follows it; otherwise the data runs to the next "endstream".
        def stream_data(dictionary)
          start = @scanner.pos
          length = dictionary[:Length]
          length = load_length(length) if length.is_a?(Ref)
          if length.is_a?(Integer) && length >= 0 && start + length <= @bytes.bytesize
            @scanner.pos = start + length
            skip_whitespace
            return @bytes.byteslice(start, length) if @scanner.match?(/endstream/n)
          end
          finish = @bytes.index("endstream", start) || @bytes.bytesize
          finish -= 1 if finish > start && @bytes.getbyte(finish - 1) == 10
          finish -= 1 if finish > start && @bytes.getbyte(finish - 1) == 13
          @scanner.pos = finish # charged as parsed: the search for endstream read these bytes
          @bytes.byteslice(start, finish - start)
        end

        def load_length(reference)
          saved = @scanner.pos
          object(reference.number)
        ensure
          @scanner.pos = saved
        end

        def object_from_stream(stream_number, index, number)
          stream = object_stream(stream_number)
          return nil unless stream

          stream_scanner, first, header, offset_by_number = stream
          offset = (header[2 * index] == number) ? header[(2 * index) + 1] : offset_by_number[number]
          return nil unless offset && (first + offset).between?(0, stream_scanner.string.bytesize)

          scanner = @scanner
          @scanner = stream_scanner
          @scanner.pos = first + offset
          parse_top_level_value
        ensure
          @scanner = scanner if scanner
        end

        # [a scanner over the decoded bytes, /First, [number, offset, number, offset, ...], {number => offset}],
        # inflated once per object stream; false when it is not a stream. The first offset of a number wins, as a scan
        # of the header would find it.
        def object_stream(stream_number)
          @object_streams[stream_number] ||= begin
            value = object(stream_number)
            if value.is_a?(Stream)
              data = decode(value)
              first = Reader.integer(value.dictionary[:First])
              header = data.byteslice(0, first).to_s.scan(/\d+/n).map!(&:to_i)
              offset_by_number = {}
              (0...header.size).step(2) { |position| offset_by_number[header[position]] = header[position + 1] unless offset_by_number.key?(header[position]) }
              [StringScanner.new(data), first, header, offset_by_number]
            else
              false
            end
          end
        end

        # Flate, optionally with a PNG predictor (§7.4.4.4). Every filter's
        # output counts against what the file may decode in all.
        def decode(stream)
          filters = [resolve(stream.dictionary[:Filter])].flatten
          filters.compact!
          parameters = [resolve(stream.dictionary[:DecodeParms])].flatten
          filters.each_with_index.reduce(stream.data) do |data, (filter, position)|
            raise Prawn::Errors::MalformedPDF, "Unsupported filter #{filter.inspect}: only Flate is read" unless filter == FLATE

            inflated = inflate(data)
            @decoded_bytes_left -= inflated.bytesize
            @scanned_bytes_left += inflated.bytesize * SCANS_PER_BYTE
            unpredict(inflated, resolve(parameters[position]))
          end
        end

        # Input fed a chunk at a time, output taken as it comes, so that a bomb stops at the ceiling instead of filling
        # memory. A truncated or padded stream keeps what inflated before the damage.
        def inflate(data)
          zstream = Zlib::Inflate.new
          output = +"".b
          collect = lambda do |chunk|
            output << chunk
            raise LimitExceeded, "Object streams inflate to more than the file may decode" if output.bytesize > @decoded_bytes_left
          end
          0.step(data.bytesize - 1, INFLATE_CHUNK_BYTES) { |offset| zstream.inflate(data.byteslice(offset, INFLATE_CHUNK_BYTES), &collect) }
          zstream.finish(&collect)
          output
        rescue Zlib::Error => error
          raise Prawn::Errors::MalformedPDF, "Corrupt object stream: #{error.message}" if output.empty?

          output
        ensure
          zstream&.reset # closing an unfinished stream warns otherwise
          zstream&.close
        end

        def unpredict(data, parameters)
          return data if data.empty? || !parameters.is_a?(Hash) || Reader.integer(parameters[:Predictor]) < 10

          colors = Reader.integer(parameters[:Colors], 1)
          bits = Reader.integer(parameters[:BitsPerComponent], 8)
          columns = Reader.integer(parameters[:Columns], 1)
          raise Prawn::Errors::MalformedPDF, "Bad predictor parameters #{parameters.inspect[0, 100]}" unless PREDICTOR_COLORS.cover?(colors) && PREDICTOR_BITS_PER_COMPONENT.include?(bits) && columns.positive?

          pixel_width = [(colors * bits + 7) / 8, 1].max
          row_width = (colors * bits * columns + 7) / 8
          return +"".b if 1 + row_width > data.bytesize

          output = String.new(capacity: data.bytesize, encoding: ::Encoding::BINARY)
          position = 0
          while position + 1 + row_width <= data.bytesize
            filter = data.getbyte(position)
            start = output.bytesize
            output << data.byteslice(position + 1, row_width)
            unpredict_row(output, filter, start, pixel_width, row_width) if filter.between?(1, 4)
            position += 1 + row_width
          end
          output
        end

        # Decodes in place the row of output starting at start; the row above the first one is zeros.
        def unpredict_row(output, filter, start, pixel_width, row_width)
          above = start - row_width
          row_width.times do |index|
            at = start + index
            left = (filter == 2 || index < pixel_width) ? 0 : output.getbyte(at - pixel_width)
            up = (filter == 1 || above < 0) ? 0 : output.getbyte(above + index)
            predicted = case filter
            when 1 then left
            when 2 then up
            when 3 then (left + up) / 2
            else paeth(left, up, (index < pixel_width || above < 0) ? 0 : output.getbyte(above + index - pixel_width))
            end
            output.setbyte(at, (output.getbyte(at) + predicted) & 0xFF)
          end
        end

        def paeth(left, up, up_left)
          estimate = left + up - up_left
          distances = [(estimate - left).abs, (estimate - up).abs, (estimate - up_left).abs]
          return left if distances[0] <= distances[1] && distances[0] <= distances[2]

          (distances[1] <= distances[2]) ? up : up_left
        end

        def skip_whitespace
          @scanner.skip(WHITESPACE)
        end

        # StringScanner#peek_byte, which strscan only has from Ruby 3.4.
        def next_byte
          @scanner.string.getbyte(@scanner.pos)
        end

        # A stray delimiter, ")", ">", "]", "{" or "}", is skipped as viewers do.
        def parse_value
          byte = next_byte
          if STRAY_DELIMITER_START_BYTES.key?(byte)
            @scanner.skip(STRAY_DELIMITERS)
            byte = next_byte
          end
          case byte
          when 47 then Name.new(value: name_bytes)
          when 40 then parse_literal_string
          when 60
            (@scanner.string.getbyte(@scanner.pos + 1) == 60) ? parse_dictionary : parse_hex_string
          when 91 then parse_array
          when 43, 45, 46, 48..57 then parse_number
          when nil then raise Prawn::Errors::MalformedPDF, "Unexpected end of data"
          else parse_keyword
          end
        end

        def name_bytes
          @scanner.pos += 1 # the slash, which the callers have seen
          name = @scanner.scan(NAME_BODY)
          name.include?("#") ? name.gsub(/#(\h\h)/n) { |escape| escape[1, 2].hex.chr } : name
        end

        # An unsigned integer short enough to be a Fixnum is read byte by byte, without a String.
        def parse_number
          string = @scanner.string
          start = position = @scanner.pos
          integer = 0
          while DIGIT_BYTES.cover?(byte = string.getbyte(position)) && position - start < MAX_INTEGER_DIGITS
            integer = (integer * 10) + byte - 48
            position += 1
          end
          return parse_number_token if position == start || byte == 46 || DIGIT_BYTES.cover?(byte)

          @scanner.pos = position
          reference_or_integer(integer)
        end

        def parse_number_token
          token = @scanner.scan(NUMBER) || raise(Prawn::Errors::MalformedPDF, "Bad number at #{@scanner.pos}")
          return Real.new(source: token) if token.include?(".")
          return token.to_i if token.start_with?("+", "-")

          reference_or_integer(token.to_i)
        end

        # A reference of generation 0, nearly all of them, is the same Ref every time.
        def reference_or_integer(integer)
          return (@references[integer] ||= Ref.new(number: integer, generation: 0)) if @scanner.skip(REFERENCE_TAIL_ZERO)
          return Ref.new(number: integer, generation: @scanner[1].to_i) if @scanner.skip(REFERENCE_TAIL)

          integer
        end

        def parse_keyword
          keyword = @scanner.scan(KEYWORD)
          case keyword
          when "true" then true
          when "false" then false
          when "null" then nil
          else raise Prawn::Errors::MalformedPDF, "Unexpected #{keyword[0, 20].inspect} at #{@scanner.pos}"
          end
        end

        def parse_dictionary
          @scanner.pos += 2
          nest
          dictionary = {}
          loop do
            skip_whitespace
            break if next_byte == 62 && @scanner.skip(/>>/n)
            raise Prawn::Errors::MalformedPDF, "Unterminated dictionary" if @scanner.eos?

            unless next_byte == 47
              parse_value # a value without its key: dropped, as viewers do
              next
            end

            key = name_bytes.to_sym
            skip_whitespace
            break if next_byte == 62 && @scanner.skip(/>>/n)

            dictionary[key] = parse_value
          end
          dictionary
        ensure
          @nesting_depth -= 1
        end

        def parse_array
          @scanner.pos += 1
          nest
          array = []
          loop do
            skip_whitespace
            if next_byte == 93
              @scanner.pos += 1
              break
            end
            raise Prawn::Errors::MalformedPDF, "Unterminated array" if @scanner.eos?

            array << parse_value
          end
          array
        ensure
          @nesting_depth -= 1
        end

        def nest
          @nesting_depth += 1
          raise LimitExceeded, "Arrays and dictionaries nested deeper than #{MAX_NESTING_DEPTH} levels" if @nesting_depth > MAX_NESTING_DEPTH
        end

        def parse_hex_string
          @scanner.pos += 1
          hex = @scanner.scan(/[^>]*/n).delete("^0-9A-Fa-f")
          @scanner.skip(/>/n)
          ByteString.new([hex].pack("H*"))
        end

        def parse_literal_string
          @scanner.pos += 1
          output = +"".b
          depth = 1
          loop do
            output << @scanner.scan(/[^\\()]*/n)
            case @scanner.getch
            when "("
              depth += 1
              output << "("
            when ")"
              depth -= 1
              break if depth.zero?

              output << ")"
            when "\\" then output << literal_escape
            when nil then break
            end
          end
          ByteString.new(output)
        end

        def literal_escape
          if (octal = @scanner.scan(/[0-7]{1,3}/n))
            (octal.to_i(8) & 0xFF).chr
          elsif @scanner.skip(/\r\n|\r|\n/n)
            ""
          else
            character = @scanner.getch.to_s
            LITERAL_ESCAPES.fetch(character, character)
          end
        end
      end
    end
  end
end
