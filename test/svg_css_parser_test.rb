# frozen_string_literal: true

require_relative "test_helper"
require "gamba/svg"
require "timeout"

# Prawn::SVG::CSS::Parser against what css_parser 3.4 and addressable gave prawn-svg on the same stylesheets: each
# expected value below is theirs, quirks included. 80,000 random stylesheets read the same when this parser replaced
# them; test/oracle_examples/svg_css_* compare the pages drawn.
class SvgCssParserTest < Minitest::Test
  Parser = Gamba::Prawn::SVG::CSS::Parser
  LOADED_SHEETS = {"b.css" => "@import url(b.css); b { fill: blue }", "c.css" => "c { fill: green }"}.freeze

  class Loader
    attr_reader :urls

    def initialize
      @urls = []
    end

    def load(url)
      @urls << url
      LOADED_SHEETS.fetch(url) { raise Gamba::Prawn::SVG::UrlLoader::Error, "missing" }
    end
  end

  def test_comments_go_and_an_unclosed_one_stays
    assert_rule_sets [[["b"], [["fill", "blue", false]]], [["/* unclosed c"], [["fill", "green", false]]]],
      "/* a { fill: red } */ <!-- b { fill: blue } --> /* unclosed c { fill: green }"
  end

  def test_rules_of_every_medium_count_and_charset_is_skipped
    assert_rule_sets [[["a"], [["fill", "red", false]]], [["b"], [["fill", "blue", false]]], [["c"], [["fill", "green", false]]]],
      %(@charset "utf-8"; a { fill: red } @media print, screen { b { fill: blue } } c { fill: green })
  end

  def test_an_important_value_holds_against_a_later_plain_one
    assert_rule_sets [[["a"], [["fill", "red", true], ["stroke", "y", true]]]],
      "a { fill: red !important; fill: blue; Stroke: x !IMPORTANT; stroke: y !important; opacity: !important }"
  end

  def test_a_semicolon_inside_an_unclosed_parenthesis_continues_the_value
    assert_rule_sets [[["a"], [["fill", "url(#b; stroke: c)", false], ["opacity", "1", false], ["x", "(; y: 2; z: 3)", false]]]],
      "a { fill: url(#b; stroke: c); opacity: 1; x: (; y: 2; z: 3) }"
  end

  def test_a_block_nested_too_deep_is_skipped_and_an_unclosed_one_kept
    assert_rule_sets [[["a"], [["fill", "red", false]]], [["stroke: green b"], [["fill", "black", false]]]],
      "a { fill: red; { fill: blue; { } } stroke: green } b { fill: black"
  end

  def test_selectors_and_properties_are_split_and_normalized
    assert_rule_sets [[["a", "", "b c"], [["fill", "red", false], ["stroke-width", "2", false]]]],
      "  a ,\n , b\tc , { FILL : red ; Stroke-Width:2;; :x; y:; }"
  end

  def test_quotes_and_escaped_braces_follow_css_parser
    assert_rule_sets [[["a"], [["content", %("}"), false], ["fill", "red", false]]], [["b"], []]],
      %(a { content: "}"; fill: red } b\\{ { fill: blue })
  end

  def test_font_face_rules_come_through_as_rule_sets
    assert_rule_sets [[["@font-face"], [["font-family", %("alice"), false], ["src", %{url("data:font/ttf;base64,AA==")}, false]]]],
      %(@font-face { font-family: "alice"; src: url("data:font/ttf;base64,AA==") })
  end

  def test_imports_are_joined_as_addressable_joined_them_and_loaded_once
    loader = Loader.new
    warnings = []
    parser = Parser.new(url_loader: loader, warnings:)
    parser.add_block!("@import url(a/../b.css); @import './c.css' print; @import url(http://alice@example.com:080/x/./y.css);\n" \
      "@import url(//example.com:0/z.css); @import \"../../d.css\"; @import url(/e/../../f.css); @import url(?q); @import url(b.css);\n" \
      "a { fill: red }")

    assert_equal [[["c"], [["fill", "green", false]]], [["b"], [["fill", "blue", false]]], [["a"], [["fill", "red", false]]]],
      parser.rule_sets.map { [_1.selectors, _1.declarations] }
    assert_equal ["a/../b.css", "c.css", "http://alice@example.com:80/x/y.css", "//example.com/z.css", "d.css", "/f.css", "?q", "b.css"], loader.urls
    assert_equal 6, warnings.size
    assert_equal "Failed to load @import CSS from a/../b.css: missing", warnings.first
  end

  def test_an_import_addressable_rejected_is_left_to_the_loader
    loader = Loader.new
    warnings = []
    Parser.new(url_loader: loader, warnings:).add_block!(%(@import "./alice:sheet.css"; a { fill: red }))

    assert_equal ["alice:sheet.css"], loader.urls
    assert_equal ["Failed to load @import CSS from alice:sheet.css: missing"], warnings
  end

  def test_imports_are_dropped_without_a_loader
    assert_rule_sets [[["a"], [["fill", "red", false]]]], "@import url(b.css); a { fill: red }"
  end

  def test_crafted_stylesheets_read_in_linear_time
    length = 100_000
    Timeout.timeout(10) do
      Parser.new.add_block!("/*" * length)
      Parser.new.add_block!("a { b: (#{";" * length}#{")" * length}")
      Parser.new.add_block!("a { b: (#{"; )" * length}")
      Parser.new.add_block!("a #{"{" * length}#{"}" * length}")
      Parser.new.add_block!("a { b: c#{" " * length}d !important }")
      Parser.new.add_block!("\n#{" " * length}a#{"\n \n" * length}")
      Parser.new(url_loader: Loader.new).add_block!("@import url(/#{"a/" * length}#{"../" * length}b.css);#{"@import " * length}")
    end
  end

  private

  def assert_rule_sets(expected, stylesheet)
    parser = Parser.new
    parser.add_block!(stylesheet)

    assert_equal expected, parser.rule_sets.map { [_1.selectors, _1.declarations] }
  end
end
