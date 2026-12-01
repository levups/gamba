# frozen_string_literal: true

require "zlib"

module Gamba
  module TrueType
    # WOFF 1.0 (W3C, 2012): an sfnt font whose tables are each compressed with zlib, read back into the TrueType or
    # OpenType font it holds. WOFF 2.0 fonts go to Woff2.
    module Woff
      SIGNATURE = "wOFF".b
      SIGNATURE_2 = "wOF2".b
      HEADER_SIZE = 44
      ENTRY_SIZE = 20
      # The largest font it unpacks: fonts the web serves weigh a few megabytes, crafted ones would claim gigabytes.
      MAXIMUM_SFNT_SIZE = 64 * 1024 * 1024
      # zlib expands a byte at most about a thousandfold: a kilobyte at a time stays under a megabyte past the limit.
      INFLATE_CHUNK_BYTES = 1024

      def self.woff?(bytes)
        bytes.start_with?(SIGNATURE, SIGNATURE_2)
      end

      # The sfnt bytes of a WOFF font.
      def self.decode(bytes)
        return Woff2.decode(bytes) if bytes.start_with?(SIGNATURE_2)
        raise Error, "Malformed font: a WOFF header is 44 bytes" if bytes.bytesize < HEADER_SIZE

        flavor, length, table_count, _reserved, sfnt_size = bytes.unpack("@4 N N n n N")
        raise Error, "Malformed font: the WOFF length is #{length}, the file #{bytes.bytesize} bytes" unless length == bytes.bytesize
        raise Error, "Malformed font: the WOFF unpacks to #{sfnt_size} bytes, more than #{MAXIMUM_SFNT_SIZE}" if sfnt_size > MAXIMUM_SFNT_SIZE
        raise Error, "Malformed font: its table directory runs past the file" if HEADER_SIZE + (table_count * ENTRY_SIZE) > bytes.bytesize

        unpacked = 0
        tables = (0...table_count).to_h do |index|
          tag, offset, compressed_length, length = bytes.unpack("@#{HEADER_SIZE + (index * ENTRY_SIZE)} a4 N N N")
          raise Error, "Malformed font: WOFF table #{tag.inspect} runs past the file" if offset + compressed_length > bytes.bytesize || compressed_length > length

          unpacked += length
          raise Error, "Malformed font: the WOFF tables unpack past #{sfnt_size} bytes" if unpacked > sfnt_size

          data = bytes.byteslice(offset, compressed_length)
          [tag, (compressed_length == length) ? data : inflate(data, length, tag)]
        end
        validate_head!(tables["head"]&.bytesize)

        Subset.assemble(tables, sfnt_version: flavor)
      end

      # Shorter than its fixed fields, assembling the font would write its checksum adjustment past the table.
      def self.validate_head!(length)
        raise Error, "Malformed font: no head table" unless length
        raise Error, "Malformed font: its head table is too short" if length < File::MINIMUM_TABLE_SIZES["head"]
      end

      # Inflated in chunks, stopping once past the length the table declares.
      def self.inflate(data, length, tag)
        inflater = Zlib::Inflate.new
        output = +"".b
        (0...data.bytesize).step(INFLATE_CHUNK_BYTES) do |position|
          output << inflater.inflate(data.byteslice(position, INFLATE_CHUNK_BYTES))
          raise Error, "Malformed font: WOFF table #{tag.inspect} unpacks past its #{length} bytes" if output.bytesize > length
        end
        output << inflater.finish
        raise Error, "Malformed font: WOFF table #{tag.inspect} unpacks to #{output.bytesize} bytes, not #{length}" unless output.bytesize == length

        output
      rescue Zlib::Error => error
        raise Error, "Malformed font: WOFF table #{tag.inspect} does not inflate (#{error.message})"
      ensure
        inflater&.close
      end
    end
  end
end
