# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/rexml_trees"
require "gamba/svg"
require "timeout"

# Prawn::SVG::XMLParser against REXML::Document.new: the same tree, node for node, or the same error, on prawn-svg's
# samples, on the forms each branch of the parser takes or leaves to REXML, and on samples mutated from a seed.
# XML_FUZZ_SEED and XML_FUZZ_CASES choose them.
class SvgXmlParserTest < Minitest::Test
  Parser = Gamba::Prawn::SVG::XMLParser
  SEED = Integer(ENV.fetch("XML_FUZZ_SEED", "20261208"))
  CASES = Integer(ENV.fetch("XML_FUZZ_CASES", "400"))
  SAMPLES = Oracle.sample_svgs
  SVG = %(<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">)
  # Pieces of XML that move a mutated document from one branch of the parser to another.
  PIECES = [
    "<", ">", "&", "&amp;", "&#0;", "&#x41;", "&post;", '"', "'", "/", "=", " ", "\f", "\t", "\r", "\r\n", "é", "\u0000",
    "<!--", "-->", "<![CDATA[", "]]>", "<?", "?>", "<!", "x:", "xml:", "xlink:", "xmlns:", "xmlns:x='u'", " x:a='1'", " a='2'", "</g>", "<g>", "<g/>",
    "<!DOCTYPE svg>", %(<!DOCTYPE svg SYSTEM "a.dtd">), "PUBLIC", "<?xml version='1.0'?>", "<?post alice?>", "\uFEFF", "\xFF".b
  ].freeze

  FORMS = {
    "plain" => "#{SVG}<g id='a' class=\"b\"><rect width='1'/>Alice &amp; Bob</g></svg>",
    "declaration" => %(<?xml version="1.0" encoding="utf-8" standalone="no"?>\n#{SVG}</svg>),
    "declaration without encoding" => "<?xml version='1.1' standalone='yes' ?>#{SVG}</svg>",
    "declaration in upper case" => %(<?XML version="1.0"?>#{SVG}</svg>),
    "declaration in another encoding" => %(<?xml version="1.0" encoding="ISO-8859-1"?>#{SVG}</svg>),
    "declaration standing alone wrongly" => %(<?xml version="1.0" standalone="maybe"?>#{SVG}</svg>),
    "declaration not first" => %(\n<?xml version="1.0"?>#{SVG}</svg>),
    "public doctype" => %(<?xml version="1.0"?>\n<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN"\n  "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">\n<!-- a -->\n#{SVG}</svg>),
    "system doctype" => %(<!DOCTYPE svg SYSTEM "svg.dtd">#{SVG}</svg>),
    "bare doctype" => %(<!DOCTYPE svg >#{SVG}</svg>),
    "doctype with a bad public id" => %(<!DOCTYPE svg PUBLIC "{bad}" "svg.dtd">#{SVG}</svg>),
    "doctype with only a public id" => %(<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN">#{SVG}</svg>),
    "doctype with entities" => %(<!DOCTYPE svg [<!ENTITY post "Alice's post">]>#{SVG}<text title="&post;">&post;</text></svg>),
    "doctype after the root" => %(#{SVG}</svg><!DOCTYPE svg>),
    "two doctypes" => %(<!DOCTYPE svg><!DOCTYPE svg>#{SVG}</svg>),
    "instructions and comments" => %(<?xml-stylesheet href="a.css"?><!-- one -->\n<?empty?>#{SVG}<?inside  x ?><!-- two --></svg><!-- after -->\n),
    "comment holding --" => "#{SVG}<!-- a -- b --></svg>",
    "comment ending in --->" => "#{SVG}<!-- a ---></svg>",
    "comment holding --!>" => "#{SVG}<!-- a --!> b --></svg>",
    "comment ending in --!>" => "#{SVG}<!-- a --!></svg>",
    "comment ending in -- >" => "#{SVG}<!-- a -- ></svg>",
    "empty comment" => "#{SVG}<!----></svg>",
    "comment of one dash" => "#{SVG}<!---></svg>",
    "comment holding single dashes" => "#{SVG}<!- - a - b - -><!-- - a-b - --></svg>",
    "unclosed comment" => "#{SVG}<!-- a",
    "unclosed cdata" => "#{SVG}<style><![CDATA[a ]] ]></style></svg>",
    "cdata holding brackets" => "#{SVG}<style><![CDATA[a ]]]]></style></svg>",
    "unclosed instruction" => "#{SVG}<?post a ? >",
    "cdata" => "#{SVG}<style><![CDATA[rect { fill: red } /* <g> */]]></style></svg>",
    "cdata outside the root" => "<![CDATA[x]]>#{SVG}</svg>",
    "line endings" => %(#{SVG}\r\n<text x="1\r\n2">a\rb\r\nc</text></svg>),
    "single quotes holding double ones" => %(#{SVG}<text font-family='"Alice"'>x</text></svg>),
    "spaces around equals" => %(#{SVG}<rect width = "1"\n\theight\t=\t'2' /></svg>),
    "form feed" => %(#{SVG}<rect\fwidth="1"/></svg>),
    "adjacent single-quoted attributes" => "#{SVG}<rect x='1'y='2'></rect></svg>",
    "attributes without spaces" => %(#{SVG}<rect width="1"height="2"/></svg>),
    "undeclared prefix" => "#{SVG}<x:rect/></svg>",
    "undeclared attribute prefix" => %(#{SVG}<rect x:width="1"/></svg>),
    "xml prefix" => %(#{SVG}<text xml:space="preserve" xml:lang="en">a  b</text></svg>),
    "xml element prefix" => %(#{SVG}<xml:g/></svg>),
    "prefix declared on the element" => %(#{SVG}<x:g xmlns:x="https://example.com/x" x:a="1"/></svg>),
    "prefix out of scope" => %(#{SVG}<g xmlns:x="https://example.com/x"/><x:g/></svg>),
    "binding xml" => %(#{SVG}<g xmlns:xml="https://example.com/"/></svg>),
    "binding xmlns" => %(#{SVG}<g xmlns:xmlns="https://example.com/"/></svg>),
    "one name in one namespace" => %(#{SVG}<g xmlns:a="https://example.com/" xmlns:b="https://example.com/" a:x="1" b:x="2"/></svg>),
    "prefix declared after its use" => %(<svg x:a="1" a="2" xmlns:x="https://example.com/"/>),
    "prefix declared after its use, second" => %(<svg a="2" x:a="1" xmlns:x="https://example.com/"/>),
    "prefix rebound by an element with content" => %(<svg xmlns:a="https://example.com/a" xmlns:b="https://example.com/b"><g xmlns:b="https://example.com/a"></g><rect a:x="1" b:x="2"/></svg>),
    "prefix rebound by an empty element" => %(<svg xmlns:a="https://example.com/a" xmlns:b="https://example.com/b"><g xmlns:b="https://example.com/a"/><rect a:x="1" b:x="2"/></svg>),
    "prefix declared by a sibling with content" => %(<svg><g xmlns:x="https://example.com/x"></g><x:g/></svg>),
    "non-ASCII names" => %(<svg xmlns="http://www.w3.org/2000/svg"><café été="1"/><gé:a xmlns:gé="https://example.com/"/></svg>),
    "duplicate attribute" => %(#{SVG}<rect width="1" width="2"/></svg>),
    "character references" => %(#{SVG}<text title="&lt;&#65;&#x42;&quot;">&gt;&amp;&#233;</text></svg>),
    "undeclared and illegal references" => %(#{SVG}<text title="&post;">&post;&#0;</text></svg>),
    "illegal character" => "#{SVG}<text>\u0001</text></svg>",
    "less-than in an attribute" => %(#{SVG}<text title="a<b"/></svg>),
    "unclosed" => "#{SVG}<g></svg>",
    "mismatched" => "#{SVG}<g></h></svg>",
    "end tag with spaces" => "#{SVG}<g></g \n></svg>",
    "end tag extending the name" => "#{SVG}<g></gx></svg>",
    "end tag with a prefix" => %(#{SVG}<g xmlns:g="https://example.com/"></g:g></svg>),
    "end tag without a name" => "#{SVG}<g></></svg>",
    "end tag without a start" => "#{SVG}</svg></svg>",
    "extra root" => "#{SVG}</svg><svg/>",
    "text outside the root" => "#{SVG}</svg>post",
    "no root" => "<!-- only -->",
    "empty" => "",
    "truncated" => %(#{SVG}<rect width="1),
    "name with three parts" => "#{SVG}<a:b:c/></svg>",
    "byte order mark" => "\uFEFF#{SVG}</svg>",
    "binary" => "#{SVG}<text>café</text></svg>".b,
    "invalid UTF-8" => "#{SVG}<text>\xFF</text></svg>".b,
    "ISO-8859-1 string" => "#{SVG}<text>café</text></svg>".encode("ISO-8859-1"),
    "UTF-16 string" => "#{SVG}</svg>".encode("UTF-16LE")
  }.freeze

  def test_each_form_parses_as_rexml_parses_it
    FORMS.each do |name, xml|
      assert_equal RexmlTrees.outcome { REXML::Document.new(xml) }, RexmlTrees.outcome { Parser.parse(xml) }, name
    end
  end

  # Only what the parser leaves to REXML falls back: another error, such as a timeout raised from another thread,
  # propagates. REXML's tree parser would wrap this one in a ParseException.
  def test_an_error_in_the_parser_propagates
    interruption = Class.new(StandardError)
    REXML::Comment.singleton_class.alias_method(:original_new, :new)
    REXML::Comment.define_singleton_method(:new) { |*| raise interruption }
    assert_raises(interruption) { Parser.parse("#{SVG}<!-- a --></svg>") }
  ensure
    REXML::Comment.singleton_class.alias_method(:new, :original_new)
    REXML::Comment.singleton_class.remove_method(:original_new)
  end

  def test_an_io_parses_as_rexml_parses_it
    xml = "#{SVG}<rect/></svg>"
    assert_equal RexmlTrees.outcome { REXML::Document.new(StringIO.new(xml)) }, RexmlTrees.outcome { Parser.parse(StringIO.new(xml)) }
  end

  def test_the_samples_parse_as_rexml_parses_them
    skip CORPUS_MISSING_MESSAGE if SAMPLES.empty?

    SAMPLES.each do |path|
      xml = File.binread(path)
      assert_equal RexmlTrees.outcome { REXML::Document.new(xml) }, RexmlTrees.outcome { Parser.parse(xml) }, path
    end
  end

  def test_mutated_samples_parse_as_rexml_parses_them
    skip CORPUS_MISSING_MESSAGE if SAMPLES.empty?

    random = Random.new(SEED)
    samples = SAMPLES.map { File.binread(_1) }
    differences = CASES.times.filter_map do |index|
      xml = mutate(samples.sample(random:), random)
      expected = RexmlTrees.outcome { REXML::Document.new(xml) }
      "case #{index}: #{xml.inspect[0, 200]}" unless expected == RexmlTrees.outcome { Parser.parse(xml) }
    end
    assert_empty differences, "seed #{SEED}"
  end

  # Nested elements declaring, rebinding and using a few prefixes, which the samples seldom do.
  def test_random_namespace_declarations_parse_as_rexml_parses_them
    random = Random.new(SEED)
    differences = CASES.times.filter_map do |index|
      xml = namespaced_document(random)
      "case #{index}: #{xml}" unless RexmlTrees.outcome { REXML::Document.new(xml) } == RexmlTrees.outcome { Parser.parse(xml) }
    end
    assert_empty differences, "seed #{SEED}"
  end

  def test_prefixes_declared_at_each_level_parse_in_linear_time
    xml = "<svg>#{Array.new(20_000) { %(<g xmlns:p#{_1}="https://example.com/">) }.join}#{"</g>" * 20_000}</svg>"
    Timeout.timeout(10) { Parser.parse(xml) }
  end

  # REXML before 3.4.5 counts the document's elements on each node added to it, and Parent#children copies them all.
  # Parser.new, never REXML's tree parser, which old versions make quadratic here too.
  def test_nodes_around_the_root_parse_in_linear_time
    nodes = "<!---->\n<?post alice?>" * 20_000
    Timeout.timeout(10) { Parser.new("#{nodes}<svg/>#{nodes}").parse }
  end

  private

  def namespaced_document(random)
    prefixes = %w[a b c]
    uris = %w[https://example.com/1 https://example.com/2]
    element = lambda do |depth|
      prefix = prefixes.sample(random:) if random.rand < 0.3
      name = prefix ? "#{prefix}:g" : "g"
      attributes = Array.new(random.rand(0..4)) do
        case random.rand(3)
        when 0 then %(xmlns:#{prefixes.sample(random:)}="#{uris.sample(random:)}")
        when 1 then %(#{prefixes.sample(random:)}:x="1")
        else %(x="1")
        end
      end.uniq { _1.split("=").first }
      attributes.prepend(*prefixes.sample(random.rand(0..3), random:).map { %(xmlns:#{_1}="#{uris.sample(random:)}") }) if depth == 0
      attributes.uniq! { _1.split("=").first }
      children = (depth < 3) ? Array.new(random.rand(0..3)) { element.call(depth + 1) }.join : ""
      (children.empty? && random.rand < 0.5) ? "<#{name} #{attributes.join(" ")}/>" : "<#{name} #{attributes.join(" ")}>#{children}</#{name}>"
    end
    element.call(0)
  end

  def mutate(xml, random)
    xml = xml.byteslice(0, random.rand(200..3000)) if random.rand < 0.3
    random.rand(1..4).times do
      position = random.rand(xml.bytesize + 1)
      piece = PIECES.sample(random:).b
      xml = case random.rand(3)
      when 0 then xml.byteslice(0, position) + piece + xml.byteslice(position..)
      when 1 then xml.byteslice(0, position) + xml.byteslice((position + random.rand(1..5))..).to_s
      else xml.byteslice(0, position) + piece + xml.byteslice((position + 1)..).to_s
      end
    end
    (random.rand < 0.5) ? xml.force_encoding(Encoding::UTF_8) : xml
  end
end
