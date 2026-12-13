# frozen_string_literal: true

require_relative "test_helper"
require "gamba/svg"

# Random SVG trees and CSS selectors from a seed: each selector Gamba matches without XPath must find the elements
# prawn-svg's XPath finds, quirks included. CSS_FUZZ_SEED and CSS_FUZZ_CASES choose them.
class CssFuzzTest < Minitest::Test
  SEED = Integer(ENV.fetch("CSS_FUZZ_SEED", "20261213"))
  CASES = Integer(ENV.fetch("CSS_FUZZ_CASES", "200"))
  SELECTORS_PER_TREE = 12
  SVG = Gamba::Prawn::SVG
  NAMESPACES = %(xmlns="http://www.w3.org/2000/svg" xmlns:svg="http://www.w3.org/2000/svg" xmlns:x="urn:x" ) +
    %(xmlns:xlink="http://www.w3.org/1999/xlink")
  ELEMENT_NAMES = %w[g g rect rect circle text style node svg:rect svg:g x:rect x:g].freeze
  SELECTOR_NAMES = ["", "", "*", "g", "rect", "circle", "text", "node", "style", "é"].freeze
  CLASSES = %w[a b c a-b é].freeze
  VALUES = ["x", "x y", "y-x", "", "xy", "x-y", "-x", "é", "&amp;x", "x&quot;", "&apos;"].freeze
  SELECTOR_VALUES = ["x", "x y", "y-x", "", "xy", "x-", "é", "&x", %(x"), "'", "y"].freeze
  ATTRIBUTE_KEYS = %w[data-f data-f href class id xmlns].freeze
  OPERATORS = ["", "=", "^=", "$=", "*=", "~=", "|="].freeze
  SEPARATORS = [" ", " ", "  ", "\t"].freeze
  COMBINATORS = [" ", " > ", " + ", " ~ ", ">", "+", " > > "].freeze
  PSEUDO_CLASSES = [":first-child", ":last-child", ":first-child:last-child", ":"].freeze
  ATTLIST = %(<!DOCTYPE svg [<!ATTLIST rect class CDATA "a" data-f CDATA "x">]>)

  def test_native_matching_finds_what_xpath_finds
    random = Random.new(SEED)
    compared = 0
    failures = []
    CASES.times do |index|
      source = svg(random)
      root = SVG::Document.parse(source)
      stylesheets = SVG::CSS::Stylesheets.new(root)
      stylesheets.send(:index_elements)
      SELECTORS_PER_TREE.times do
        text = selector(random)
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
    assert_empty failures.first(3), "seed #{SEED}, #{failures.size} selectors differ"
    assert_operator compared, :>=, CASES * SELECTORS_PER_TREE / 2, "seed #{SEED}"
  end

  private

  def svg(random)
    doctype = (random.rand(8).zero? ? ATTLIST : "")
    %(#{doctype}<svg #{NAMESPACES}><g class="a">#{tree(random, 0)}</g>#{tree(random, 0)}#{wide(random)}</svg>)
  end

  def tree(random, depth)
    Array.new(random.rand(0..3)) do
      name = ELEMENT_NAMES.sample(random:)
      inner = (depth < 3) ? tree(random, depth + 1) : ""
      inner = "t#{inner}<!-- c -->" if random.rand < 0.3
      "<#{name} #{attributes(random)}>#{inner}</#{name}>"
    end.join
  end

  def wide(random)
    return "" unless random.rand(4).zero?

    children = Array.new(random.rand(5..40)) do
      name = ELEMENT_NAMES.sample(random:)
      "<#{name} #{attributes(random)}/>"
    end
    "<g>#{children.join}</g>"
  end

  def attributes(random)
    attributes = []
    attributes << %(class="#{CLASSES.sample(random.rand(1..2), random:).join(SEPARATORS.sample(random:))}") if random.rand < 0.6
    attributes << %(id="#{%w[i j].sample(random:)}") if random.rand < 0.3
    attributes << %(data-f="#{VALUES.sample(random:)}") if random.rand < 0.5
    attributes << %(#{%w[href xlink:href x:data-f x:class].sample(random:)}="#{VALUES.sample(random:)}") if random.rand < 0.3
    attributes << %(xmlns="#{%w[urn:y http://www.w3.org/2000/svg].sample(random:)}") if random.rand < 0.1
    attributes.join(" ")
  end

  def selector(random)
    parts = []
    parts << COMBINATORS.sample(random:).strip if random.rand < 0.05
    parts << compound(random)
    random.rand(0..3).times { parts << COMBINATORS.sample(random:) << compound(random) }
    parts.join
  end

  def compound(random)
    text = +SELECTOR_NAMES.sample(random:)
    text << ".#{CLASSES.sample(random:)}" if random.rand < 0.4
    text << "##{%w[i j].sample(random:)}" if random.rand < 0.15
    text << attribute_selector(random) if random.rand < 0.4
    text << PSEUDO_CLASSES.sample(random:) if random.rand < 0.3
    text.empty? ? "*" : text
  end

  def attribute_selector(random)
    key = ATTRIBUTE_KEYS.sample(random:)
    operator = OPERATORS.sample(random:)
    return "[#{key}]" if operator.empty?

    value = SELECTOR_VALUES.sample(random:)
    quoted = case random.rand(3)
    when 0 then %("#{value.gsub('"', '\\"')}")
    when 1 then "'#{value.gsub("'", "\\\\'")}'"
    else value.empty? ? "x" : value.delete(" ")
    end
    "[#{key}#{operator}#{quoted}]"
  end
end
