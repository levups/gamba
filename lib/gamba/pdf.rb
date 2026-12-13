# frozen_string_literal: true

module Gamba
  module PDF
    # PDF syntax: numbers, names, strings, arrays and dictionaries, as ISO 32000-1 §7.3 writes them.
    module Core
      Name = Data.define(:value)
      # A real number read from another file, written back exactly as it was read.
      Real = Data.define(:source) do
        def to_f = source.to_f
      end

      # Objects that build their dictionary when the document is written, once every reference they hold is known.
      module Serializable
      end
      LiteralString = Class.new(String)
      ByteString = Class.new(String)

      DELIMITER_OR_IRREGULAR_BYTES = ((0..32).to_a + [35, 37, 40, 41, 47, 60, 62, 91, 93, 123, 125] + (127..255).to_a).freeze
      LITERAL_STRING_ESCAPES = {"(" => "\\(", ")" => "\\)", "\\" => "\\\\", "\r" => "\\r"}.freeze
      LITERAL_STRING_ESCAPED = /[\\\r()]/
      REGULAR_NAME = %r{\A[!-~&&[^#%()<>\[\]{}/]]*\z}
      # Dictionary keys read from other files are symbols too: past a size no document of ours reaches, stop caching.
      NAME_CACHE_LIMIT = 10_000
      NAME_BY_SYMBOL = Hash.new do |cache, symbol|
        name = escape_name(symbol.to_s).freeze
        (cache.size < NAME_CACHE_LIMIT) ? cache[symbol] = name : name
      end

      module_function

      def escape_name(name)
        return "/#{name}" if name.match?(REGULAR_NAME)

        (+"/").concat(*name.b.each_byte.map { |byte| DELIMITER_OR_IRREGULAR_BYTES.include?(byte) ? format("#%02X", byte) : byte.chr })
      end

      # Five decimals, trailing zeros dropped but one: 1 is "1.0", 0.5 is "0.5", 1/3 is "0.33333".
      def real(number)
        digits = format("%.5f", number)
        digits.chop! while digits.getbyte(-1) == 48 && digits.getbyte(-2) != 46
        digits
      end

      def real_params(numbers)
        numbers.map { real(_1) }.join(" ")
      end

      # Integers as integers, other numbers to five decimals without a trailing ".0".
      def number(value)
        return value.to_s if value.is_a?(Integer)

        digits = real(value)
        digits.delete_suffix!(".0")
        digits
      end

      def serialize(value, in_content_stream = false)
        case value
        when nil then "null"
        when true then "true"
        when false then "false"
        when Numeric then number(value)
        when Symbol then NAME_BY_SYMBOL[value]
        # Names read from other files are escaped every time: caching them would keep every font subset name forever.
        when Name then escape_name(value.value)
        when Real then value.source
        when LiteralString then literal_string(value)
        when ByteString then "<#{value.unpack1("H*")}>"
        when Time then "(#{date(value)})"
        when String then "<#{(in_content_stream ? value : utf16be(value)).unpack1("H*")}>"
        when Array, Hash then serialize_into(+"", value, in_content_stream)
        when Reference then value.to_s
        when Serializable then serialize(value.to_hash, in_content_stream)
        else raise Prawn::Errors::FailedObjectConversion, "This object cannot be serialized to PDF (#{value.inspect})"
        end
      end

      # An array or a dictionary appended to buffer, its entries too, rather than each entry a string of its own.
      def serialize_into(buffer, value, in_content_stream)
        case value
        when Array
          buffer << "["
          value.each_with_index do |entry, index|
            buffer << " " unless index.zero?
            serialize_into(buffer, entry, in_content_stream)
          end
          buffer << "]"
        when Hash
          buffer << "<<"
          separator = ""
          value.each do |key, entry|
            buffer << separator << serialize(key.to_sym) << " "
            separator = "\n"
            serialize_into(buffer, entry, in_content_stream)
          end
          buffer << ">>"
        else buffer << serialize(value, in_content_stream)
        end
      end
      private_class_method :serialize_into

      # PDF::Core's name for serialize, which code written for Prawn calls, prawn-svg among it.
      def pdf_object(object, in_content_stream = false)
        serialize(object, in_content_stream)
      end

      def date(time)
        offset = time.strftime("%z")
        "#{time.strftime("D:%Y%m%d%H%M%S")}#{offset[0, 3]}'#{offset[3, 2]}'"
      end

      # What serialize writes between a string's delimiters.
      def string_bytes(value)
        case value
        when Time then date(value)
        when LiteralString, ByteString then value.b
        else utf16be(value)
        end
      end

      def utf16be(string)
        "\xFE\xFF".b + string.encode(::Encoding::UTF_16BE).b
      end

      def literal_string(bytes)
        "(#{bytes.match?(LITERAL_STRING_ESCAPED) ? bytes.gsub(LITERAL_STRING_ESCAPED, LITERAL_STRING_ESCAPES) : bytes})"
      end
    end
  end
end
