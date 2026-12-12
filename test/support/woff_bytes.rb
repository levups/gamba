# frozen_string_literal: true

require "zlib"

module WoffBytes
  private

  # A WOFF 1.0 file of the font's tables, each compressed with zlib where that makes it smaller.
  def woff_bytes(font)
    count = font.unpack1("@4 n")
    tables = (0...count).map { |index| font.unpack("@#{12 + (index * 16)} a4 N N N").then { |tag, checksum, offset, length| [tag, checksum, font.byteslice(offset, length)] } }
    directory = +"".b
    body = +"".b
    tables.each do |tag, checksum, data|
      packed = Zlib::Deflate.deflate(data, 9)
      packed = data if packed.bytesize >= data.bytesize
      directory << [tag, 44 + (20 * count) + body.bytesize, packed.bytesize, data.bytesize, checksum].pack("a4 N4")
      body << packed << ("\0" * ((4 - (packed.bytesize % 4)) % 4))
    end
    sfnt_size = 12 + (16 * count) + tables.sum { |_tag, _checksum, data| (data.bytesize + 3) & ~3 }
    ["wOFF", font.unpack1("N"), 44 + directory.bytesize + body.bytesize, count, 0, sfnt_size, 1, 0, 0, 0, 0, 0, 0].pack("a4 N N n n N n n N5") + directory + body
  end
end
