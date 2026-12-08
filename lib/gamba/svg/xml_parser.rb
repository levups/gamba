# frozen_string_literal: true

require "strscan"

module Gamba
  # Gamba: the REXML tree REXML::Document.new builds, built from the XML SVG files hold with one StringScanner, in a
  # third less time. Only what REXML would build is built here: anything else (a DTD's internal subset, another
  # encoding, a form this parser does not take, an error) goes to REXML::Document.new, which gives its own tree or
  # error. Entities, their expansion limits and character checks stay REXML's: they apply when its nodes are read.
  # test/svg_xml_parser_test.rb compares both on the samples and on random documents; bench/svg/xml_parsers.rb measures.
  class Prawn::SVG::XMLParser
    # ASCII names, a subset of REXML's QNAME_STR: a name holding other letters stops short and goes to REXML.
    QNAME = /(?:([A-Za-z_][-A-Za-z0-9._]*):)?([A-Za-z_][-A-Za-z0-9._]*)/
    SPACES = /[ \t\r\n]+/
    EQUAL = /[ \t\r\n]*=[ \t\r\n]*/
    QUOTE = /["']/
    DOUBLE_QUOTED = /[^"]*/
    SINGLE_QUOTED = /[^']*/
    TEXT = /[^<]+/
    BLANK = /\A[ \t\r\n]*\z/
    INSTRUCTION_BODY = /\A(?:[ \t\r\n]+(.*))?\z/m
    DOCTYPE = /!DOCTYPE[ \t\r\n]+((?:[A-Za-z_][-A-Za-z0-9._]*:)?[A-Za-z_][-A-Za-z0-9._]*)(?:[ \t\r\n]+(?:PUBLIC[ \t\r\n]+"([-\x20\r\na-zA-Z0-9()+,.\/:=?;!*@$_%#']*)"|(SYSTEM))[ \t\r\n]+"([^"]*)")?[ \t\r\n]*>/
    DECLARATION = /\A[ \t\r\n]+version[ \t\r\n]*=[ \t\r\n]*(?:"([^"]*)"|'([^']*)')(?:[ \t\r\n]+encoding[ \t\r\n]*=[ \t\r\n]*(?:"((?i:UTF-8))"|'((?i:UTF-8))'))?(?:[ \t\r\n]+standalone[ \t\r\n]*=[ \t\r\n]*(?:"(yes|no)"|'(yes|no)'))?[ \t\r\n]*\z/
    XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"
    UTF_8_ENCODINGS = [Encoding::UTF_8, Encoding::US_ASCII, Encoding::BINARY].freeze
    # What this parser leaves to REXML.
    Unsupported = Class.new(StandardError)

    def self.parse(data)
      new(data).parse
    rescue Unsupported
      # A document this parser does not take: REXML reads it again and decides, with its own tree or error. Any
      # other error, such as a timeout raised from another thread, propagates.
      REXML::Document.new(data)
    end

    def initialize(data)
      raise Unsupported unless data.is_a?(String) && UTF_8_ENCODINGS.include?(data.encoding)

      data = data.dup.force_encoding(Encoding::UTF_8) unless data.encoding == Encoding::UTF_8
      # A byte order mark, or bytes that are no UTF-8: REXML detects the encoding, or refuses them.
      raise Unsupported if !data.valid_encoding? || data.start_with?("\uFEFF")

      @scanner = StringScanner.new(data)
      @document = REXML::Document.new
      @context = @document
      @names = []
      @namespaces = [{"xml" => XML_NAMESPACE}]
    end

    def parse
      scanner = @scanner
      until scanner.eos?
        if scanner.skip("<")
          if scanner.skip("/")
            end_tag
          elsif scanner.skip("!--")
            comment
          elsif scanner.skip("![CDATA[")
            cdata
          elsif scanner.skip("?")
            instruction
          elsif scanner.match?("!")
            doctype
          else
            start_tag
          end
        else
          text(scanner.scan(TEXT))
        end
      end
      raise Unsupported unless @root && @names.empty?

      @document
    end

    private

    def start_tag
      scanner = @scanner
      name = scanner.scan(QNAME) or raise Unsupported
      raise Unsupported if @root && @names.empty?

      prefixes = scanner[1] ? [scanner[1]] : []
      scope = @namespaces.last
      value_by_name = {}
      prefix_by_expanded_name = nil
      closed = false
      loop do
        scanner.skip(SPACES)
        break if scanner.skip(">")
        break closed = true if scanner.skip("/>")

        attribute = scanner.scan(QNAME) or raise Unsupported
        prefix = scanner[1]
        local_name = scanner[2]
        raise Unsupported unless scanner.skip(EQUAL) && (quote = scanner.scan(QUOTE))

        value = scanner.scan((quote == '"') ? DOUBLE_QUOTED : SINGLE_QUOTED)
        raise Unsupported unless scanner.skip(quote) && !value_by_name.key?(attribute)

        if prefix == "xmlns"
          # REXML refuses to bind xmlns, and xml to any other namespace.
          raise Unsupported if local_name == "xmlns" || local_name == "xml"

          scope = scope.dup if scope.equal?(@namespaces.last)
          scope[local_name] = value
        elsif prefix
          prefixes << prefix unless prefix == "xml"
          # Two attributes of one name in one namespace, as REXML resolves them while it reads the tag: a prefix not
          # declared yet has none.
          expanded_name = [scope[prefix], local_name]
          prefix_by_expanded_name ||= {}
          raise Unsupported if prefix_by_expanded_name.key?(expanded_name)

          prefix_by_expanded_name[expanded_name] = prefix
        elsif prefix_by_expanded_name&.key?([nil, local_name])
          raise Unsupported
        end
        value_by_name[attribute] = value
      end
      raise Unsupported unless prefixes.all? { scope.key?(_1) }

      @root = true
      element = @context.add_element(name)
      attributes = element.attributes
      checked { value_by_name.each { |attribute, value| attributes[attribute] = REXML::Attribute.new(attribute, value) } }
      return if closed

      @names << name
      @namespaces << scope
      @context = element
    end

    def end_tag
      scanner = @scanner
      name = scanner.scan(QNAME)
      scanner.skip(SPACES)
      raise Unsupported unless name && scanner.skip(">") && @names.last == name

      @names.pop
      @namespaces.pop
      @context = @context.parent
    end

    # XML 1.0 §2.5: a comment holds no "--", so the first one must close it, as "-->". Anything else, such as "--->"
    # or "--!>", goes to REXML, which refuses it.
    def comment
      text = text_until("--")
      raise Unsupported unless @scanner.skip(">")

      @context.add(REXML::Comment.new(text))
    end

    def cdata
      raise Unsupported if @names.empty?

      @context.add(REXML::CData.new(text_until("]]>")))
    end

    # The text up to the first delimiter, found by a plain search, with the scanner moved past the delimiter.
    def text_until(delimiter)
      scanner = @scanner
      finish = scanner.string.byteindex(delimiter, scanner.pos) or raise Unsupported
      text = scanner.string.byteslice(scanner.pos, finish - scanner.pos)
      scanner.pos = finish + delimiter.bytesize
      text
    end

    def instruction
      scanner = @scanner
      at_start = scanner.pos == 2
      target = scanner.scan(QNAME) or raise Unsupported
      body = text_until("?>")
      if target.casecmp?("xml")
        declaration = DECLARATION.match(body) if target == "xml" && at_start
        raise Unsupported unless declaration

        @document.add(REXML::XMLDecl.new(declaration[1] || declaration[2], declaration[3] || declaration[4], declaration[5] || declaration[6]))
      else
        content = INSTRUCTION_BODY.match(body) or raise Unsupported
        @context.add(REXML::Instruction.new(target, content[1]))
      end
    end

    def doctype
      raise Unsupported if @root || @document.doctype || !@scanner.scan(DOCTYPE)

      scanner = @scanner
      if scanner[3]
        REXML::DocType.new([scanner[1], "SYSTEM", scanner[4], nil], @document)
      elsif scanner[4]
        REXML::DocType.new([scanner[1], "PUBLIC", scanner[2], scanner[4]], @document)
      else
        REXML::DocType.new([scanner[1], nil, nil, nil], @document)
      end
    end

    def text(text)
      if @names.empty?
        raise Unsupported unless BLANK.match?(text)

        # REXML keeps the blanks before the root, but drops those after a DOCTYPE or the root.
        @document.add(checked { REXML::Text.new(text, @document.whitespace, nil, true) }) unless @root || @document.doctype
      elsif (last = @context[-1]).instance_of?(REXML::Text)
        last << text
      else
        @context.add(checked { REXML::Text.new(text, @context.whitespace, nil, true) })
      end
    end

    # REXML's nodes check their raw text, and raise a bare RuntimeError on an illegal character or reference, which its
    # tree parser turns into a ParseException: left to REXML, which raises that. Subclasses, such as Timeout::Error,
    # propagate.
    def checked
      yield
    rescue RuntimeError => exception
      raise unless exception.instance_of?(RuntimeError)

      raise Unsupported
    end
  end
end
