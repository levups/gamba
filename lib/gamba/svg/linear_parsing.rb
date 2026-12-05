# frozen_string_literal: true

module Gamba
  # What prawn-svg read with regular expressions from attributes an SVG's author writes (style, transform, an image's
  # svgView fragment), read with searches that never backtrack instead, giving the same results: a backtracking
  # engine takes time quadratic in a crafted attribute's length with those expressions, these take linear time on
  # every Ruby. test/svg_linear_parsing_test.rb compares each method with the expression it replaces.
  module Prawn::SVG::LinearParsing
    WHITESPACE_RUN = /[ \t\r\n\f\v]+/
    NON_WHITESPACE = /[^ \t\r\n\f\v]/
    NON_NEWLINE = /[^\n]/
    # The usual declaration, "name: value", in one match: possessive quantifiers leave nothing to backtrack into.
    PLAIN_DECLARATION = /\A[ \t\r\n\f\v]*+([^ \t\r\n\f\v:][^:]*+):[ \t\r\n\f\v]*+([^ \t\r\n\f\v].*+)\z/m
    SEPARATOR_RUN = /([ \t\r\n\f\v,]+)/
    # \w in a Ruby regular expression: ASCII letters, digits and underscore, bytes no UTF-8 sequence holds.
    # What follows "(" when a call has no arguments: ")", or the end of the string.
    EMPTY_ARGUMENTS = [nil, ")".ord].freeze
    WORD_BYTES = [*"a".."z", *"A".."Z", *"0".."9", "_"].to_h { [_1.ord, true] }.freeze

    module_function

    # string.gsub(/(^\s*)|(\s*$)/, ""): whitespace at the start and end of the string goes, and whitespace between
    # characters goes where it holds a line break, but for one line break when the last one in it follows no other.
    def strip_lines(string)
      string.gsub(WHITESPACE_RUN) do |run|
        start = Regexp.last_match.byteoffset(0).first
        if start.zero? || start + run.bytesize == string.bytesize then ""
        elsif (newline = run.rindex("\n")) then (newline.positive? && run[newline - 1] == "\n") ? "" : "\n"
        else run
        end
      end
    end

    # The property and value of declaration.match(/\s*(.[^:]*)\s*:\s*(.[^;]*)\s*(;|\Z)/i), for a declaration holding no
    # semicolon, or nil. The expression starts its property at the first character past the leading whitespace and
    # ends it at the next colon; failing that, a colon there ends a property of the last whitespace before it that is
    # no line break. Its value starts past the whitespace after the colon, or at the last character that is no line
    # break when only whitespace follows.
    def css_declaration(declaration)
      plain = PLAIN_DECLARATION.match(declaration)
      return plain.captures if plain

      last = declaration.rindex(NON_NEWLINE)
      first = last && declaration.index(NON_WHITESPACE)
      return unless first

      colon = declaration.index(":", first + 1)
      return [declaration[first...colon], css_value(declaration, colon, last)] if colon && last > colon
      return unless declaration[first] == ":" && last > first && first.positive?

      property_start = declaration.rindex(NON_NEWLINE, first - 1)
      [declaration[property_start...first], css_value(declaration, first, last)] if property_start
    end

    def css_value(declaration, colon, last)
      start = declaration.index(NON_WHITESPACE, colon + 1)
      declaration[start || last..]
    end

    # The name and arguments of string.match(/(\w+)\(([^)]*)\)/), or nil.
    def first_call(string)
      calls(string, empty_arguments: true).first
    end

    # string.scan(/\s*(\w+)\(([^)]+)\)\s*/): the name and arguments of each call, arguments not empty; with
    # empty_arguments, those of /(\w+)\(([^)]*)\)/ instead. Each match starts after the previous one.
    def calls(string, empty_arguments: false)
      found = []
      position = 0
      opening = -1
      while (opening = string.byteindex("(", opening + 1))
        name_start = opening
        name_start -= 1 while name_start > position && WORD_BYTES[string.getbyte(name_start - 1)]
        next if name_start == opening || (!empty_arguments && EMPTY_ARGUMENTS.include?(string.getbyte(opening + 1)))

        closing = string.byteindex(")", opening + 1) || break
        found << [string.byteslice(name_start...opening), string.byteslice((opening + 1)...closing)]
        position = closing + 1
        opening = closing
      end
      found
    end

    # string.split(/\s*[,\s]\s*/): the fields between separators, each whitespace with at most one comma, so that a
    # run of whitespace and commas holds as many separators as commas, one at least; trailing empty fields dropped
    # as split drops them.
    def arguments(string)
      parts = string.split(SEPARATOR_RUN)
      fields = [parts.first || +""]
      parts.drop(1).each_slice(2) do |separator, field|
        (separator.count(",") - 1).times { fields << +"" }
        fields << (field || +"")
      end
      fields.pop while fields.last&.empty?
      fields
    end
  end
end
