module Gamba
  module Prawn::SVG::CSS
    class Stylesheets
      attr_reader :root, :font_face_rules

      def initialize(root, url_loader: nil, warnings: [])
        @root = root
        @parser = Prawn::SVG::CSS::Parser.new(url_loader:, warnings:)
        @font_face_rules = []
      end

      def load
        REXML::XPath.match(root, "//style").each { |source| @parser.add_block!(source.texts.map(&:value).join) }
        associate_xpath_styles_with_elements(gather_xpath_styles)
      end

      private

      def gather_xpath_styles
        xpath_styles = []
        order = 0

        @parser.rule_sets.each do |rule_set|
          declarations = rule_set.declarations

          rule_set.selectors.each do |selector_text|
            if selector_text.strip == "@font-face"
              @font_face_rules << declarations
              next
            end

            next unless (selector = Prawn::SVG::CSS::SelectorParser.parse(selector_text))

            xpath = css_selector_to_xpath(selector)
            specificity = calculate_specificity(selector)
            specificity << order
            order += 1

            xpath_styles << [xpath, declarations, specificity]
          end
        end

        xpath_styles.sort_by(&:last)
      end

      def associate_xpath_styles_with_elements(xpath_styles)
        element_styles = {}

        xpath_styles.each do |steps, declarations, _|
          matching_elements(steps).each do |element|
            (element_styles[element] ||= []).concat declarations
          end
        end

        element_styles
      end

      # Gamba: one compound selector at a time, each matched once from every element the steps before it found.
      # Joined into one XPath, "g g g" became //g//g//g, which REXML evaluates without merging the paths that reach
      # the same element: on nested elements, exponential.
      def matching_elements(steps)
        elements = REXML::XPath.match(root, steps.first).uniq
        steps.drop(1).each do |step|
          found = {}.compare_by_identity
          elements.each { |element| REXML::XPath.match(element, ".#{step}").each { found[_1] = true } }
          elements = found.keys
        end
        elements
      rescue REXML::ParseException
        # Gamba: a selector XPath cannot write, such as an element named "1", matches nothing; prawn-svg let
        # REXML's error fail the document.
        []
      end

      # Gamba: an XPath 1.0 literal has no escape, so a value holding both quotes is a concat() of pieces that do not;
      # prawn-svg escaped quotes with a backslash, which let a selector's value write its own XPath.
      def xpath_quote(value)
        return unless value
        return %("#{value}") unless value.include?('"')
        return %('#{value}') unless value.include?("'")

        "concat(#{value.split('"', -1).map { %("#{_1}") }.join(%(, '"', ))})"
      end

      RECOGNIZED_PSEUDO_CLASSES = %w[first-child last-child link visited hover active focus].freeze

      # Gamba: REXML's XPath parser splits predicates at brackets, even inside a string literal, so a value holding
      # one would end the predicate early and write the rest as XPath: such a selector matches nothing.
      BRACKET = /[\[\]]/

      # Gamba: a CSS name that is not an XML name, such as "-z", is no element's or attribute's name; written into
      # the XPath, "//-z" read as a subtraction and matched a number, which the next step of the selector crashed on.
      XML_NAME = /\A#{REXML::XMLTokens::NAME}\z/o

      def css_selector_to_xpath(selector)
        return ["//*[false()]"] if selector.any? { |element| bracketed_value?(element) || foreign_name?(element) }

        selector.map do |element|
          pseudo_classes = Set.new(element[:pseudo_class])
          require_function_name = false
          never_match = false

          result = case element[:combinator]
          when :child
            +"/"
          when :adjacent
            pseudo_classes << "first-child"
            +"/following-sibling::"
          when :siblings
            +"/following-sibling::"
          else
            +"//"
          end

          positions = []
          lang_predicates = []
          href_predicates = []
          pseudo_classes.each do |pc|
            case pc
            when "first-child" then positions << "1"
            when "last-child" then positions << "last()"
            when /^nth-child\((.+)\)$/ then positions << parse_nth_child_expression($1)
            when /^lang\((.+)\)$/ then lang_predicates << $1
            when "link" then href_predicates << true
            when "visited", "hover", "active", "focus" then never_match = true
            else
              never_match = true unless RECOGNIZED_PSEUDO_CLASSES.include?(pc)
            end
          end

          unless positions.empty?
            result << "*" unless require_function_name
            require_function_name = true

            logic = if positions.length == 1
              positions.first
            else
              positions.map { |position| "position()=#{position}" }.join(" and ")
            end

            result << "[#{logic}]"
          end

          if require_function_name
            result << "[name()=#{xpath_quote element[:name]}]" if element[:name]
          else
            result << (element[:name] || "*")
          end

          result << (element[:class] || []).map { |name| "[contains(concat(' ',@class,' '), ' #{name} ')]" }.join
          result << (element[:id] || []).map { |name| "[@id='#{name}']" }.join

          (element[:attribute] || []).each do |key, operator, value|
            case operator
            when nil
              result << "[@#{key}]"
            when "="
              result << "[@#{key}=#{xpath_quote value}]"
            when "^="
              result << "[starts-with(@#{key}, #{xpath_quote value})]"
            when "$="
              result << "[substring(@#{key}, string-length(@#{key}) - #{value.length - 1}) = #{xpath_quote value}]"
            when "*="
              result << "[contains(@#{key}, #{xpath_quote value})]"
            when "~="
              result << "[contains(concat(' ',@#{key},' '), #{xpath_quote " #{value} "})]"
            when "|="
              result << "[contains(concat('-',@#{key},'-'), #{xpath_quote "-#{value}-"})]"
            end
          end

          lang_predicates.each do |lang|
            result << "[lang(#{xpath_quote lang})]"
          end

          result << "[@href or @xlink:href]" unless href_predicates.empty?

          result << "[false()]" if never_match

          result
        end
      end

      def bracketed_value?(element)
        (element[:attribute] || []).any? { |_key, _operator, value| value&.match?(BRACKET) } ||
          (element[:pseudo_class] || []).any? { _1.match?(BRACKET) }
      end

      def foreign_name?(element)
        names = (element[:attribute] || []).map(&:first)
        names << element[:name] if element[:name] && element[:name] != "*"
        names.any? { |name| !name.match?(XML_NAME) }
      end

      def parse_nth_child_expression(expr)
        expr = expr.strip

        return "(position() mod 2 = 1)" if expr == "odd"
        return "(position() mod 2 = 0)" if expr == "even"
        return expr if expr.match?(/\A\d+\z/)

        match = expr.match(/\A(-?\d*)n\s*([+-]\s*\d+)?\z/)
        return "false()" unless match

        a = case match[1]
        when "", "+" then 1
        when "-" then -1
        else match[1].to_i
        end
        b = match[2] ? match[2].gsub(/\s/, "").to_i : 0

        if a.zero?
          b.to_s
        elsif a.positive?
          if b <= 0
            "(position() mod #{a} = #{b % a} and position() >= #{[b, 1].max})"
          else
            "(position() mod #{a} = #{b % a} and position() >= #{b})"
          end
        elsif b <= 0
          # a is negative: matches positions b, b+a, b+2a, ... while > 0
          # i.e. position() <= b and (position() - b) mod |a| = 0
          "false()"
        else
          "((position() - #{b}) mod #{a.abs} = 0 and position() >= 1 and position() <= #{b})"
        end
      end

      def calculate_specificity(selector)
        selector.reduce([0, 0, 0]) do |(a, b, c), element|
          [
            a + (element[:id] || []).length,
            b + (element[:class] || []).length + (element[:attribute] || []).length + (element[:pseudo_class] || []).length,
            c + ((element[:name] && element[:name] != "*") ? 1 : 0)
          ]
        end
      end
    end
  end
end
