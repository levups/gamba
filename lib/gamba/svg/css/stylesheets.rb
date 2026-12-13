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
        index_elements
        @style_elements.each { |source| @parser.add_block!(source.texts.map(&:value).join) }
        associate_styles_with_elements(gather_styles)
      end

      private

      def index_elements
        @elements = []
        @style_elements = []
        @siblings_by_element = {root => [root]}.compare_by_identity
        @position_by_element = {root => 0}.compare_by_identity
        stack = [root]
        while (element = stack.pop)
          @elements << element
          @style_elements << element if element.name == "style" && default_namespace?(element)
          children = element.children.grep(REXML::Element)
          children.each_with_index do |child, position|
            @siblings_by_element[child] = children
            @position_by_element[child] = position
          end
          children.reverse_each { |child| stack << child }
        end
      end

      def gather_styles
        styles = []
        order = 0

        @parser.rule_sets.each do |rule_set|
          declarations = rule_set.declarations

          rule_set.selectors.each do |selector_text|
            if selector_text.strip == "@font-face"
              @font_face_rules << declarations
              next
            end

            next unless (selector = Prawn::SVG::CSS::SelectorParser.parse(selector_text))

            specificity = calculate_specificity(selector)
            specificity << order
            order += 1

            styles << [selector, declarations, specificity]
          end
        end

        styles.sort_by(&:last)
      end

      def associate_styles_with_elements(styles)
        element_styles = {}

        styles.each do |selector, declarations, _|
          matching_elements(selector).each do |element|
            (element_styles[element] ||= []).concat declarations
          end
        end

        element_styles
      end

      def matching_elements(selector)
        if selector.any? { |compound| bracketed_value?(compound) || foreign_name?(compound) }
          []
        elsif native?(selector)
          native_matching_elements(selector)
        else
          xpath_matching_elements(css_selector_to_xpath(selector))
        end
      end

      POSITIONAL_PSEUDO_CLASSES = %w[first-child last-child].freeze

      # Gamba: the selectors matched without XPath, to the same elements, quirks included: test/css_fuzz_test.rb
      # compares both. The others (lang(), :link, nth-child, pseudo classes that never match, prefixed names, "~"
      # with a position) keep XPath.
      def native?(selector)
        selector.all? do |compound|
          pseudo_classes = compound[:pseudo_class] || []
          pseudo_classes.all? { POSITIONAL_PSEUDO_CLASSES.include?(_1) } &&
            (pseudo_classes.empty? || compound[:combinator] != :siblings) &&
            !compound[:name]&.include?(":") &&
            (compound[:attribute] || []).all? { |key, _operator, _value| key.match?(XML_NAME) && !key.include?(":") }
        end
      end

      def native_matching_elements(selector)
        @selector = selector
        @matched_by_element = []
        @nested_by_element = []
        @preceded_by_element = []
        last = selector.size - 1
        @elements.select { |element| matches?(element, last) }
      end

      def matches?(element, index)
        compound = @selector[index]
        return false unless compound_matches?(element, compound)
        return true if index.zero?

        case compound[:combinator]
        when :child
          !element.equal?(root) && matched?(element.parent, index - 1)
        when :adjacent
          position = @position_by_element[element]
          position.positive? && matched?(@siblings_by_element[element][position - 1], index - 1)
        when :siblings
          preceded?(element, index - 1)
        else
          nested?(element, index - 1)
        end
      end

      def matched?(element, index)
        matched_by_element = (@matched_by_element[index] ||= {}.compare_by_identity)
        matched_by_element.fetch(element) { matched_by_element[element] = matches?(element, index) }
      end

      def nested?(element, index)
        nested_by_element = (@nested_by_element[index] ||= {}.compare_by_identity)
        chain = []
        found = false
        until element.equal?(root)
          known = nested_by_element[element]
          unless known.nil?
            found = known
            break
          end
          chain << element
          element = element.parent
          if matched?(element, index)
            found = true
            break
          end
        end
        chain.each { |link| nested_by_element[link] = found }
        found
      end

      def preceded?(element, index)
        preceded_by_element = (@preceded_by_element[index] ||= {}.compare_by_identity)
        siblings = @siblings_by_element[element]
        position = @position_by_element[element]
        chain = []
        found = false
        while position.positive?
          known = preceded_by_element[siblings[position]]
          unless known.nil?
            found = known
            break
          end
          chain << siblings[position]
          position -= 1
          if matched?(siblings[position], index)
            found = true
            break
          end
        end
        chain.each { |link| preceded_by_element[link] = found }
        found
      end

      # Gamba: as the XPath matched. A position, or "+", tested the name with name()=, against the prefixed name, which
      # "*" never equals; "+" took the next element. Otherwise the name had to be in the default namespace. Classes
      # are separated by spaces only, and a missing attribute reads as "".
      def compound_matches?(element, compound)
        name = compound[:name]
        pseudo_classes = compound[:pseudo_class]
        adjacent = compound[:combinator] == :adjacent
        if adjacent || pseudo_classes&.any?
          return false if name && element.expanded_name != name

          siblings = @siblings_by_element[element]
          return false if !adjacent && pseudo_classes.include?("first-child") && !siblings.first.equal?(element)
          return false if pseudo_classes&.include?("last-child") && !siblings.last.equal?(element)
        elsif name && name != "*"
          return false unless element.name == name && default_namespace?(element)
        end

        compound[:class]&.each do |class_name|
          classes = attribute_value(element, "class")
          return false unless classes&.include?(class_name) && " #{classes} ".include?(" #{class_name} ")
        end
        compound[:id]&.each { |id| return false unless attribute_value(element, "id") == id }
        compound[:attribute]&.each do |key, operator, value|
          actual = attribute_value(element, key)
          matching = case operator
          when nil then !actual.nil?
          when "=" then actual == value
          when "^=" then actual.to_s.start_with?(value)
          when "$=" then actual.to_s.end_with?(value)
          when "*=" then actual.to_s.include?(value)
          when "~=" then " #{actual} ".include?(" #{value} ")
          when "|=" then "-#{actual}-".include?("-#{value}-")
          end
          return false unless matching
        end
        true
      end

      def default_namespace?(element)
        element.prefix.empty? || element.namespace == element.namespace("")
      end

      # Gamba: the attribute as XPath's @key reads it, without the defaults a DTD declares.
      def attribute_value(element, key)
        element.attributes.fetch(key, nil)&.value
      end

      # Gamba: one compound selector at a time, each matched once from every element the steps before it found.
      # Joined into one XPath, "g g g" became //g//g//g, which REXML evaluates without merging the paths that reach
      # the same element: on nested elements, exponential. A step that evaluates to a number or a boolean matches no
      # element.
      def xpath_matching_elements(steps)
        elements = REXML::XPath.match(root, steps.first).grep(REXML::Element).uniq
        steps.drop(1).each do |step|
          found = {}.compare_by_identity
          elements.each { |element| REXML::XPath.match(element, ".#{step}").grep(REXML::Element).each { found[_1] = true } }
          elements = found.keys
        end
        elements
      rescue REXML::ParseException
        # Gamba: a selector XPath cannot parse matches nothing; prawn-svg let REXML's error fail the document.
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

      # Gamba: a CSS element name that is not an XML name, such as "-z", names no element; written into the XPath,
      # "//-z" read as a subtraction and matched a number, which the next step of the selector crashed on.
      XML_NAME = /\A#{REXML::XMLTokens::NAME}\z/

      def css_selector_to_xpath(selector)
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
        name = element[:name]
        name && name != "*" && !name.match?(XML_NAME)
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
