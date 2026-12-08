# frozen_string_literal: true

# A small ICC version 2 printer profile for CMYK, built here rather than shipping a press's profile: inks mixed as
# subtractive filters over sRGB, sampled on a 2-point grid in lut16 tables. Its colours are rough; its structure is
# the one a press profile has (desc, cprt, wtpt, A2B0, B2A0, gamt), which LittleCMS reads.
module CmykProfile
  DESCRIPTION = "Gamba test CMYK"
  D50_WHITE = [0.9642, 1.0, 0.8249].freeze
  # Linear sRGB to XYZ, adapted to D50.
  SRGB_TO_XYZ = [[0.4361, 0.3851, 0.1431], [0.2225, 0.7169, 0.0606], [0.0139, 0.0971, 0.7141]].freeze

  module_function

  def bytes(description: DESCRIPTION, device_class: "prtr", color_space: "CMYK", version: 0x02100000)
    tags = [
      ["desc", (version >> 24 == 4) ? unicode_description(description) : text_description(description)],
      ["cprt", "text".b + ("\x00" * 4) + "No copyright, use freely\x00".b],
      ["wtpt", "XYZ ".b + ("\x00" * 4) + D50_WHITE.map { s15_fixed16(_1) }.pack("N3")],
      ["A2B0", lut16(4, 3) { |cmyk| lab_encoding(lab(cmyk)) }],
      ["B2A0", lut16(3, 4) { |(lightness, _a, _b)| [0, 0, 0, 1 - lightness].map { (_1 * 65_535).round } }],
      ["gamt", lut16(3, 1) { [0] }]
    ]
    directory = [tags.size].pack("N")
    data = +"".b
    offset = 128 + 4 + (tags.size * 12)
    tags.each do |signature, tag|
      directory << [signature, offset + data.bytesize, tag.bytesize].pack("a4N2")
      data << tag << ("\x00" * ((4 - (tag.bytesize % 4)) % 4))
    end
    body = directory + data
    header = [128 + body.bytesize, "", version, device_class, color_space, "Lab ", 2026, 1, 1, 0, 0, 0, "acsp", "", 0, "", "", 0, 0,
      *D50_WHITE.map { s15_fixed16(_1) }, ""].pack("N a4 N a4 a4 a4 n6 a4 a4 N a4 a4 Q> N N3 a4") + ("\x00" * 44)
    header + body
  end

  # A lut16Type on a 2-point grid: identity matrix and curves, the grid's corners from the block, given each input
  # from 0 to 1, returning 16-bit outputs.
  def lut16(inputs, outputs)
    identity = [1, 0, 0, 0, 1, 0, 0, 0, 1].map { s15_fixed16(_1) }
    curve = [0, 65_535]
    grid = [0, 1].repeated_permutation(inputs).flat_map { yield(_1) }
    ["mft2", "", inputs, outputs, 2, 0, *identity, 2, 2].pack("a4 a4 C4 N9 n2") +
      (curve * inputs).pack("n*") + grid.pack("n*") + (curve * outputs).pack("n*")
  end

  def lab(cmyk)
    cyan, magenta, yellow, black = cmyk
    rgb = [cyan, magenta, yellow].map { (1 - _1) * (1 - black) }
    x, y, z = SRGB_TO_XYZ.map { |row| row.zip(rgb).sum { _1 * _2 } }
    fx, fy, fz = [x / D50_WHITE[0], y, z / D50_WHITE[2]].map { (_1 > 0.008856) ? Math.cbrt(_1) : (7.787 * _1) + (16 / 116.0) }
    [(116 * fy) - 16, 500 * (fx - fy), 200 * (fy - fz)]
  end

  # ICC 2's 16-bit Lab: L from 0 to 100 on 0 to 0xFF00, a and b from -128 on 0, a step of 1/256.
  def lab_encoding((lightness, a, b))
    [(lightness * 652.8).round, ((a + 128) * 256).round, ((b + 128) * 256).round].map { _1.clamp(0, 65_535) }
  end

  def s15_fixed16(value)
    (value * 65_536).round & 0xFFFFFFFF
  end

  # ICC 4's multiLocalizedUnicodeType, one record in English.
  def unicode_description(text)
    utf16 = text.encode(Encoding::UTF_16BE).b
    ["mluc", "", 1, 12, "en", "US", utf16.bytesize, 28].pack("a4 a4 N2 a2 a2 N2") + utf16
  end

  def text_description(text)
    ascii = "#{text}\x00".b
    "desc".b + ("\x00" * 4) + [ascii.bytesize].pack("N") + ascii + [0, 0, 0].pack("N2n") + ("\x00" * 67)
  end
end
