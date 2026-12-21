# frozen_string_literal: true

require "strscan"

module Gamba
  # Gamba: the REXML tree REXML::Document.new builds, built from the XML SVG files hold with one StringScanner, in a
  # third less time. Only what REXML would build is built here: anything else (a DTD's internal subset, another
  # encoding, a form this parser does not take, an error) goes to REXML::Document.new, which gives its own tree or
  # error. Entities, their expansion limits and character checks stay REXML's: they apply when its nodes are read.
  class Prawn::SVG::XMLParser
    # ASCII names, a subset of REXML's QNAME_STR: a name holding other letters stops short and goes to REXML.
    QNAME = /(?:([A-Za-z_][-A-Za-z0-9._]*):)?([A-Za-z_][-A-Za-z0-9._]*)/
    SPACES = /[ \t\r\n]+/
    EQUAL = /[ \t\r\n]*=[ \t\r\n]*/
    BLANK = /\A[ \t\r\n]*\z/
    INSTRUCTION_BODY = /\A(?:[ \t\r\n]+(.*))?\z/m
    DOCTYPE = /!DOCTYPE[ \t\r\n]+((?:[A-Za-z_][-A-Za-z0-9._]*:)?[A-Za-z_][-A-Za-z0-9._]*)(?:[ \t\r\n]+(?:PUBLIC[ \t\r\n]+"([-\x20\r\na-zA-Z0-9()+,.\/:=?;!*@$_%#']*)"|(SYSTEM))[ \t\r\n]+"([^"]*)")?[ \t\r\n]*>/
    DECLARATION = /\A[ \t\r\n]+version[ \t\r\n]*=[ \t\r\n]*(?:"([^"]*)"|'([^']*)')(?:[ \t\r\n]+encoding[ \t\r\n]*=[ \t\r\n]*(?:"((?i:UTF-8))"|'((?i:UTF-8))'))?(?:[ \t\r\n]+standalone[ \t\r\n]*=[ \t\r\n]*(?:"(yes|no)"|'(yes|no)'))?[ \t\r\n]*\z/
    XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"
    UTF_8_ENCODINGS = [Encoding::UTF_8, Encoding::US_ASCII, Encoding::BINARY].freeze
    # 2026-12: REXML before 3.4.5 counts the document's elements on each Document#add, which makes the comments,
    # instructions and blanks around the root quadratic. They go in through Parent#add, as Document#add puts them once
    # it has checked for a second root element, which start_tag refuses already.
    PARENT_ADD = REXML::Parent.instance_method(:add)
    # What this parser leaves to REXML.
    Unsupported = Class.new(StandardError)

    # A document this parser does not take goes to REXML, which decides with its own tree or error. So does a bare
    # RuntimeError: REXML's nodes raise one on an illegal character or reference, which its tree parser turns into a
    # ParseException. Any other error, such as a timeout raised from another thread, propagates.
    def self.parse(xml)
      new(xml).parse
    rescue Unsupported
      REXML::Document.new(xml)
    rescue RuntimeError => exception
      raise unless exception.instance_of?(RuntimeError)

      REXML::Document.new(xml)
    end

    def initialize(xml)
      raise Unsupported unless xml.is_a?(String) && UTF_8_ENCODINGS.include?(xml.encoding)

      xml = xml.dup.force_encoding(Encoding::UTF_8) unless xml.encoding == Encoding::UTF_8
      # A byte order mark, or bytes that are no UTF-8: REXML detects the encoding, or refuses them.
      raise Unsupported if !xml.valid_encoding? || xml.start_with?("﻿")

      @scanner = StringScanner.new(xml)
      @document = REXML::Document.new
      @context = @document
      # The prefixes in scope, and for each open element the ones it rebound, with their previous URI.
      @namespaces = {"xml" => XML_NAMESPACE}
      @rebound_prefixes = []
      # 2026-12: REXML 3.4's parser forgets to restore the prefixes an element with content rebound once it ends, and
      # checks attributes for namespace conflicts against that map: kept as well, so that a conflict in either map goes
      # to REXML.
      @rexml_namespaces = {"xml" => XML_NAMESPACE}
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
          string = scanner.string
          finish = string.byteindex("<", scanner.pos) || string.bytesize
          text(string.byteslice(scanner.pos, finish - scanner.pos))
          scanner.pos = finish
        end
      end
      raise Unsupported unless @root && outside_root?

      @document
    end

    private

    def outside_root?
      @context.equal?(@document)
    end

    def start_tag
      scanner = @scanner
      name = scanner.scan(QNAME) or raise Unsupported
      raise Unsupported if @root && outside_root?

      prefixes = [scanner[1]] if scanner[1]
      namespaces = @namespaces
      rexml_namespaces = @rexml_namespaces
      value_by_name = {}
      previous_by_prefix = nil
      rexml_previous_by_prefix = nil
      expanded_names = nil
      closed = false
      loop do
        separated = scanner.skip(SPACES)
        break if scanner.skip(">")
        break closed = true if scanner.skip("/>")
        # REXML 3.5 rejects adjacent attributes that earlier versions accepted.
        raise Unsupported unless separated

        attribute = scanner.scan(QNAME) or raise Unsupported
        prefix = scanner[1]
        local_name = prefix ? scanner[2] : attribute
        raise Unsupported unless scanner.skip(EQUAL)

        if scanner.skip('"')
          value = text_until('"')
        elsif scanner.skip("'")
          value = text_until("'")
        else
          raise Unsupported
        end
        raise Unsupported if value_by_name.key?(attribute)

        if prefix == "xmlns"
          # REXML refuses to bind xmlns, and xml to any other namespace.
          raise Unsupported if local_name == "xmlns" || local_name == "xml"

          (previous_by_prefix ||= {})[local_name] = namespaces[local_name]
          (rexml_previous_by_prefix ||= {})[local_name] = rexml_namespaces[local_name]
          namespaces[local_name] = value
          rexml_namespaces[local_name] = value
        elsif prefix
          (prefixes ||= []) << prefix unless prefix == "xml"
          # Two attributes of one name in one namespace, as REXML resolves them while it reads the tag. A prefix
          # declared further on in the tag has no namespace yet, and may clash with an unprefixed name: REXML decides.
          uri = namespaces[prefix] or raise Unsupported
          expanded_names ||= {}
          expanded_name = [uri, local_name]
          rexml_expanded_name = [:rexml, rexml_namespaces[prefix], local_name]
          raise Unsupported if expanded_names.key?(expanded_name) || expanded_names.key?(rexml_expanded_name)

          expanded_names[expanded_name] = true
          expanded_names[rexml_expanded_name] = true
        end
        value_by_name[attribute] = value
      end
      raise Unsupported if prefixes&.any? { !namespaces.key?(_1) }

      @root = true
      element = @context.add_element(name)
      attributes = element.attributes
      value_by_name.each { |attribute, value| attributes[attribute] = REXML::Attribute.new(attribute, value) }
      if closed
        restore(namespaces, previous_by_prefix)
        restore(rexml_namespaces, rexml_previous_by_prefix)
      else
        @rebound_prefixes << previous_by_prefix
        @context = element
      end
    end

    # A comment, an instruction or blanks, in the open element or around the root.
    def add(node)
      context = @context
      context.equal?(@document) ? PARENT_ADD.bind_call(context, node) : context.add(node)
    end

    def end_tag
      scanner = @scanner
      raise Unsupported if outside_root? || !scanner.skip(@context.expanded_name)

      scanner.skip(SPACES)
      raise Unsupported unless scanner.skip(">")

      restore(@namespaces, @rebound_prefixes.pop)
      @context = @context.parent
    end

    def restore(namespaces, previous_by_prefix)
      previous_by_prefix&.each do |prefix, uri|
        uri ? namespaces[prefix] = uri : namespaces.delete(prefix)
      end
    end

    # XML 1.0 §2.5: a comment holds no "--", so the first one must close it, as "-->". Anything else, such as "--->"
    # or "--!>", goes to REXML, which refuses it.
    def comment
      text = text_until("--")
      raise Unsupported unless @scanner.skip(">")

      add(REXML::Comment.new(text))
    end

    def cdata
      raise Unsupported if outside_root?

      @context.add(REXML::CData.new(text_until("]]>")))
    end

    def text_until(delimiter)
      scanner = @scanner
      finish = scanner.string.byteindex(delimiter, scanner.pos) or raise Unsupported
      text = scanner.string.byteslice(scanner.pos, finish - scanner.pos)
      scanner.pos = finish + delimiter.bytesize
      text
    end

    def instruction
      scanner = @scanner
      # Parent#size, as Parent#children copies them.
      at_start = @document.size.zero?
      target = scanner.scan(QNAME) or raise Unsupported
      body = text_until("?>")
      if target.casecmp?("xml")
        declaration = DECLARATION.match(body) if target == "xml" && at_start
        raise Unsupported unless declaration

        @document.add(REXML::XMLDecl.new(declaration[1] || declaration[2], declaration[3] || declaration[4], declaration[5] || declaration[6]))
      else
        content = INSTRUCTION_BODY.match(body) or raise Unsupported
        add(REXML::Instruction.new(target, content[1]))
      end
    end

    def doctype
      raise Unsupported if @root || @doctype || !@scanner.scan(DOCTYPE)

      @doctype = true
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
      if outside_root?
        raise Unsupported unless BLANK.match?(text)

        # REXML keeps the blanks before the root, but drops those after a DOCTYPE or the root.
        add(REXML::Text.new(text, @document.whitespace, nil, true)) unless @root || @doctype
      else
        @context.add(REXML::Text.new(text, @context.whitespace, nil, true))
      end
    end
  end
end
