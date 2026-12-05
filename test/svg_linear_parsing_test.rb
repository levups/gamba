# frozen_string_literal: true

require_relative "test_helper"
require "gamba/svg"
require "timeout"

# The attributes prawn-svg read with regular expressions read the same without them: each method of
# Prawn::SVG::LinearParsing against the expression it replaces, on random strings of the characters those expressions
# treat apart, and in linear time on what made a backtracking engine take quadratic time.
class SvgLinearParsingTest < Minitest::Test
  Parsing = Gamba::Prawn::SVG::LinearParsing
  CHARACTERS = [" ", "\t", "\n", "\r", "\f", "\v", ":", ";", "(", ")", ",", "a", "B", "0", "_", "é", "-", "$"].freeze
  CASES = 20_000

  def test_each_method_reads_what_its_expression_read
    random = Random.new(20_261_129)
    CASES.times do
      string = Array.new(random.rand(0..16)) { CHARACTERS.sample(random:) }.join
      declaration = string.delete(";")

      assert_equal string.gsub(/(^\s*)|(\s*$)/, ""), Parsing.strip_lines(string), string.inspect
      assert_same_value declaration.match(/\s*(.[^:]*)\s*:\s*(.[^;]*)\s*(;|\Z)/i)&.captures&.first(2), Parsing.css_declaration(declaration), declaration
      assert_same_value string.match(/(\w+)\(([^)]*)\)/)&.captures, Parsing.first_call(string), string
      assert_equal string.scan(/\s*(\w+)\(([^)]+)\)\s*/), Parsing.calls(string), string.inspect
      assert_equal string.split(/\s*[,\s]\s*/), Parsing.arguments(string), string.inspect
    end
  end

  def test_crafted_attributes_read_in_linear_time
    length = 200_000
    Timeout.timeout(10) do
      Parsing.strip_lines("a#{" " * length}a")
      Parsing.css_declaration("a:#{"\n" * length}")
      Parsing.css_declaration(" " * length)
      Parsing.calls("0(#{"0((" * length}")
      Parsing.first_call("0(#{"0((" * length}")
      Parsing.arguments(" ," * length)
    end
  end

  private

  def assert_same_value(expected, actual, string)
    expected.nil? ? assert_nil(actual, string.inspect) : assert_equal(expected, actual, string.inspect)
  end
end
