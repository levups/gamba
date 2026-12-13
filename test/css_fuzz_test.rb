# frozen_string_literal: true

require_relative "test_helper"
require "gamba/svg"

# Random SVG trees and CSS selectors from a seed: each selector Gamba matches without XPath must find the elements
# prawn-svg's XPath finds, quirks included, and the style elements read must be the ones XPath found, in its order.
# CSS_FUZZ_SEED and CSS_FUZZ_CASES choose them.
class CssFuzzTest < Minitest::Test
  SEED = Integer(ENV.fetch("CSS_FUZZ_SEED", "20261213"))
  CASES = Integer(ENV.fetch("CSS_FUZZ_CASES", "200"))
  SELECTORS_PER_TREE = 12
  SVG = Gamba::Prawn::SVG
  NAMESPACES = %(xmlns="http://www.w3.org/2000/svg" xmlns:svg="http://www.w3.org/2000/svg" xmlns:x="urn:x" ) +
    %(xmlns:xlink="http://www.w3.org/1999/xlink")
  ELEMENT_NAMES = %w[g g rect rect circle text style node svg:rect svg:g svg:style x:rect x:g x:style].freeze
  SELECTOR_NAMES = ["", "", "*", "g", "rect", "circle", "text", "node", "style", "é"].freeze
  CLASSES = %w[a b c a-b é].freeze
  # What XPath could read otherwise than CSS: numbers, spaces, parentheses, quotes, operators.
  VALUE_CHARACTERS = ["x", "x", "y", "1", "0", ".", "-", "(", ")", " ", " ", "/", "@", "*", "|", ",", "=", ":", "$", "!",
    "<", ">", "'", '"', "é", "&"].freeze
  FIXED_VALUES = ["", "x", "x y", "x-y", "1", "01", "1.0", " 1 ", "rotate( 45 )", "f(x, y)"].freeze
  ATTRIBUTE_KEYS = %w[data-f data-f href class id xmlns].freeze
  OPERATORS = ["", "=", "^=", "$=", "*=", "~=", "|="].freeze
  SEPARATORS = [" ", " ", "  ", "\t"].freeze
  COMBINATORS = [" ", " > ", " + ", " ~ ", ">", "+", " > > "].freeze
  PSEUDO_CLASSES = [":first-child", ":last-child", ":first-child:last-child", ":"].freeze
  ATTLIST = %(<!DOCTYPE svg [<!ATTLIST rect class CDATA "a" data-f CDATA "x">]>)
  XML_ESCAPES = {"&" => "&amp;", "<" => "&lt;", '"' => "&quot;"}.freeze

  def test_native_matching_finds_what_xpath_finds
    random = Random.new(SEED)
    compared = 0
    failures = []
    CASES.times do |index|
      values = FIXED_VALUES + Array.new(8) { Array.new(random.rand(1..5)) { VALUE_CHARACTERS.sample(random:) }.join }
      source = svg(random, values)
      root = SVG::Document.parse(source)
      stylesheets = SVG::CSS::Stylesheets.new(root)
      stylesheets.send(:index_elements)
      unless stylesheets.instance_variable_get(:@style_elements) == REXML::XPath.match(root, "//style")
        failures << "case #{index}, style elements differ in #{source}"
      end
      SELECTORS_PER_TREE.times do
        text = selector(random, values)
        parsed = SVG::CSS::SelectorParser.parse(text)
        next unless parsed && stylesheets.send(:native?, parsed)
        next if parsed.any? { |compound| stylesheets.send(:bracketed_value?, compound) || stylesheets.send(:foreign_name?, compound) }

        compared += 1
        native = stylesheets.send(:native_matching_elements, parsed)
        xpath = stylesheets.send(:xpath_matching_elements, stylesheets.send(:css_selector_to_xpath, parsed))
        next if native.sort_by(&:object_id) == xpath.sort_by(&:object_id)

        failures << "case #{index}, #{text.inspect}: native #{native.map(&:to_s)}, XPath #{xpath.map(&:to_s)} in #{source}"
      end
    end
    assert_empty failures.first(3), "seed #{SEED}, #{failures.size} differ"
    assert_operator compared, :>=, CASES * SELECTORS_PER_TREE / 2, "seed #{SEED}"
  end

  def test_a_selector_of_ten_thousand_compounds_matches_as_xpath_does
    nested = 30.times.reduce("<rect/>") { |inner, _| "<g>#{inner}</g>" }
    root = SVG::Document.parse(%(<svg xmlns="http://www.w3.org/2000/svg">#{nested}<g/><g/></svg>))
    stylesheets = SVG::CSS::Stylesheets.new(root)
    stylesheets.send(:index_elements)
    ["g " * 10_000, "g > " * 10_000, "g ~ " * 10_000, "g + " * 10_000, "#{"g " * 9_999}rect"].each do |text|
      parsed = SVG::CSS::SelectorParser.parse(text)
      xpath = stylesheets.send(:xpath_matching_elements, stylesheets.send(:css_selector_to_xpath, parsed))

      assert_equal xpath, stylesheets.send(:native_matching_elements, parsed), text[0, 8]
    end
  end

  private

  def svg(random, values)
    doctype = (random.rand(8).zero? ? ATTLIST : "")
    %(#{doctype}<svg #{NAMESPACES}><g class="a">#{tree(random, values, 0)}</g>#{tree(random, values, 0)}#{wide(random, values)}</svg>)
  end

  def tree(random, values, depth)
    Array.new(random.rand(0..3)) do
      name = ELEMENT_NAMES.sample(random:)
      inner = (depth < 3) ? tree(random, values, depth + 1) : ""
      inner = "t#{inner}<!-- c -->" if random.rand < 0.3
      "<#{name} #{attributes(random, values)}>#{inner}</#{name}>"
    end.join
  end

  def wide(random, values)
    return "" unless random.rand(4).zero?

    children = Array.new(random.rand(5..40)) do
      name = ELEMENT_NAMES.sample(random:)
      "<#{name} #{attributes(random, values)}/>"
    end
    "<g>#{children.join}</g>"
  end

  def attributes(random, values)
    attributes = []
    attributes << %(class="#{CLASSES.sample(random.rand(1..2), random:).join(SEPARATORS.sample(random:))}") if random.rand < 0.6
    attributes << %(id="#{escape(%w[i j].push(values.sample(random:)).sample(random:))}") if random.rand < 0.3
    attributes << %(data-f="#{escape(values.sample(random:))}") if random.rand < 0.5
    attributes << %(#{%w[href xlink:href x:data-f x:class].sample(random:)}="#{escape(values.sample(random:))}") if random.rand < 0.3
    attributes << %(xmlns="#{%w[urn:y http://www.w3.org/2000/svg].sample(random:)}") if random.rand < 0.1
    attributes.join(" ")
  end

  def escape(value)
    value.gsub(/[&<"]/, XML_ESCAPES)
  end

  def selector(random, values)
    parts = []
    parts << COMBINATORS.sample(random:).strip if random.rand < 0.05
    parts << compound(random, values)
    random.rand(0..3).times { parts << COMBINATORS.sample(random:) << compound(random, values) }
    parts.join
  end

  def compound(random, values)
    text = +SELECTOR_NAMES.sample(random:)
    text << ".#{CLASSES.sample(random:)}" if random.rand < 0.4
    text << "##{%w[i j].sample(random:)}" if random.rand < 0.15
    text << attribute_selector(random, values) if random.rand < 0.4
    text << PSEUDO_CLASSES.sample(random:) if random.rand < 0.3
    text.empty? ? "*" : text
  end

  def attribute_selector(random, values)
    key = ATTRIBUTE_KEYS.sample(random:)
    operator = OPERATORS.sample(random:)
    return "[#{key}]" if operator.empty?

    value = values.sample(random:)
    quoted = case random.rand(3)
    when 0 then %("#{value.gsub(/["\\]/) { "\\#{_1}" }}")
    when 1 then "'#{value.gsub(/['\\]/) { "\\#{_1}" }}'"
    else value.empty? ? "x" : value.delete(" ")
    end
    "[#{key}#{operator}#{quoted}]"
  end
end
