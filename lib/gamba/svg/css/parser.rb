# frozen_string_literal: true

require "strscan"

module Gamba
  module Prawn::SVG::CSS
    # The rule sets css_parser 3.4 read from an SVG's stylesheets, read the same way, quirks included, in linear time:
    # prawn-svg used only this part of it, which brought addressable along to join @import paths.
    # test/svg_css_parser_test.rb holds css_parser's results for the cases this reproduces.
    class Parser
      # Each expression runs in linear time: every part after "@import" is optional, so the first attempt matches.
      IMPORT = /@import\s*(?:url\s*)?(?:\()?(?:\s*)["']?([^'"\s)]*)["']?\)?([\w\s,^\]()]*)\)?[;\n]?/
      TOKEN = /\s+|\\{2,}|\\?[{}\s"]|[()]|.[^\s"{}()\\]*/
      # What hid a stylesheet from browsers without CSS (CSS 2.1 §4.1.1, CDO and CDC), which css_parser removed.
      COMMENT_MARKERS = ["<!--", "-->"].freeze
      BLANK_LINE = /^\s+$/
      CLOSING_BRACE = /\}\s*$/
      MEDIA = /@media/i
      CHARSET = /@charset/i
      IMPORTANT = /\s*!important\b\s*/i
      NORMALIZED_PROPERTY = /\A[-a-z0-9_]+\z/
      WHITESPACE_RUN = /\s+/
      # RFC 3986, appendix B, as Addressable splits a URI.
      URI_PARTS = %r{\A(?:([^:/?#]+):)?(?://([^/?#]*))?([^?#]*)(?:\?([^#]*))?(?:#(.*))?\z}m
      PERCENT_ENCODED = /%[0-9a-f]{2}/i
      # Repeated ".", "..", "./" or "../": anchored and always matching, the first greedy attempt holds.
      LEADING_DOTS = %r{\A(?:\.\.?/?)*}

      # Selectors as css_parser split them, and [property, value, important] in its order: a property declared again
      # keeps its first place, and an important value its value.
      RuleSet = Data.define(:selectors, :declarations)

      attr_reader :rule_sets

      # %XX sequences decoded to their bytes, as Addressable::URI.unencode reads a URL's path.
      def self.percent_decoded(string)
        string.b.gsub(PERCENT_ENCODED) { _1[1, 2].to_i(16).chr }.force_encoding(Encoding::UTF_8)
      end

      # Without a url_loader, @import rules are dropped, as css_parser dropped them without a base URI.
      def initialize(url_loader: nil, warnings: [])
        @url_loader = url_loader
        @warnings = warnings
        @rule_sets = []
        @loaded_urls = {}
      end

      def add_block!(block)
        block = without_comments(block.encode("UTF-8", "UTF-8", invalid: :replace, undef: :replace, replace: " "))
        block.scan(IMPORT) { |path, _media| import(path.strip) } if @url_loader
        read_rule_sets(block.gsub(IMPORT, ""))
      end

      private

      def import(path)
        url = joined_url(path)
        return if @loaded_urls.key?(url)

        @loaded_urls[url] = true
        stylesheet = @url_loader.load(url)
        add_block!(stylesheet) if stylesheet
      rescue Prawn::SVG::UrlLoader::Error => exception
        @warnings << "Failed to load @import CSS from #{url}: #{exception.message}"
      end

      # /\*.*?\*/m removed, then HTML comment markers, then lines of whitespace. Past an unclosed "/*", no comment
      # closes: the expression would search for "*/" again from every later "/*".
      def without_comments(block)
        uncommented = +""
        position = 0
        while (opening = block.index("/*", position)) && (closing = block.index("*/", opening + 2))
          uncommented << block[position...opening]
          position = closing + 2
        end
        uncommented << block[position..]
        without_comment_markers(uncommented).gsub(BLANK_LINE, "")
      end

      # gsub(/<!--|-->/, "") searching strings instead: from left to right, the first marker found goes and the
      # search goes on after it. A marker's next place is searched again only once passed, so the text is read once
      # for each marker.
      def without_comment_markers(text)
        kept = +""
        position = 0
        found = COMMENT_MARKERS.to_h { [_1, text.index(_1)] }
        loop do
          found.each { |marker, index| found[marker] = text.index(marker, position) if index && index < position }
          marker, index = found.select { |_marker, index| index }.min_by(&:last)
          break unless index

          kept << text[position...index]
          position = index + marker.size
        end
        kept << text[position..]
      end

      # css_parser's state machine, without the media queries it kept: prawn-svg asked for the rules of every medium.
      def read_rule_sets(block)
        in_declarations = 0
        in_charset = in_string = in_at_media_rule = false
        selectors = +""
        declarations = +""

        scanner = StringScanner.new(block)
        until scanner.eos?
          token = scanner.scan(TOKEN)
          in_string = !in_string if token.start_with?('"')

          if in_declarations.positive?
            # Too deep: a malformed declaration block, skipped to its closing brace.
            if in_declarations > 1
              in_declarations -= 1 if token.include?("}")
              next
            end

            if !in_string && token.include?("{")
              in_declarations += 1
              next
            end

            declarations << token
            next if in_string || !token.include?("}")

            declarations.gsub!(CLOSING_BRACE, "")
            in_declarations -= 1
            declarations.strip!
            add_rule_set(selectors, declarations) unless declarations.empty?
            selectors = +""
            declarations = +""
          elsif MEDIA.match?(token)
            in_at_media_rule = true
          elsif in_at_media_rule
            in_at_media_rule = false if token.include?("{")
          elsif in_charset || CHARSET.match?(token)
            in_charset = !token.include?(";")
          elsif in_string || !token.include?("}")
            if !in_string && token.include?("{")
              selectors.strip!
              in_declarations += 1
            else
              selectors << token
            end
          end
        end

        # An unclosed block still counts.
        add_rule_set(selectors, declarations) if in_declarations.positive?
      end

      def add_rule_set(selectors, block)
        @rule_sets << RuleSet.new(
          selectors: selectors.split(",").map! { |selector| selector.gsub(WHITESPACE_RUN, " ").strip },
          declarations: declarations(block)
        )
      end

      # Declarations split at semicolons, but one inside an unclosed parenthesis, which continues the value. A
      # continuation always holds an unclosed parenthesis, so the next field closes it if it holds ")"; css_parser
      # joined and searched the whole continuation again for each field, here searched once.
      def declarations(block)
        value_by_property = {}
        continuation = nil
        continuation_colon = nil
        block.split(";") do |field|
          if continuation
            unless field.include?(")")
              continuation_colon ||= (colon = field.index(":")) && continuation.length + 1 + colon
              continuation << ";" << field
              next
            end

            if continuation_colon
              property = continuation[0, continuation_colon].strip
              next if property.empty?

              value = "#{continuation[(continuation_colon + 1)..]};#{field}".strip
            else
              next unless (colon = field.index(":"))

              value = field[(colon + 1)..].strip
              next if value.empty? || value.casecmp("!important").zero?

              property = "#{continuation};#{field[0, colon]}".strip
            end
          elsif (opening = field.index("(")) && !field.index(")", opening)
            continuation = field.dup
            continuation_colon = field.index(":")
            next
          else
            next unless (colon = field.index(":"))

            property = field[0, colon].strip
            value = field[(colon + 1)..].strip
            next if property.empty? || value.empty? || value.casecmp("!important").zero?
          end

          declare(value_by_property, property, value)
          continuation = continuation_colon = nil
        end
        value_by_property.map { |property, (value, important)| [property, value, important] }
      end

      # The value is stripped, so it never ends in the semicolon css_parser removed at this point.
      def declare(value_by_property, property, value)
        property = property.downcase.strip unless NORMALIZED_PROPERTY.match?(property)
        important = IMPORTANT.match?(value)
        value = value.sub(IMPORTANT, "").strip if important
        # Unreachable from a stripped value other than "!important", which is skipped; css_parser raised here.
        return if value.empty?
        return if value_by_property[property]&.last && !important

        value_by_property[property] = [-value, important]
      end

      # The import's path joined to an empty base, as css_parser did with Addressable: dot segments removed, a port
      # written as its number. Addressable raised on a URL it found malformed, which failed the document: such a URL
      # is left to the loaders, which load it or warn.
      def joined_url(path)
        scheme, authority, uri_path, query, fragment = URI_PARTS.match(path).captures
        [
          scheme && "#{scheme}:",
          authority && "//#{canonical_authority(authority)}",
          remove_dot_segments(uri_path),
          query && "?#{query}",
          fragment && "##{fragment}"
        ].join
      end

      # Addressable's userinfo is stripped, and its port read as a number, 0 meaning none.
      def canonical_authority(authority)
        userinfo = authority[/\A([^\[\]]*)@/, 1]
        host = authority.sub(/\A[^\[\]]*@/, "")
        port = host[/:([^:@\[\]]*)\z/, 1]
        host = host.delete_suffix(":#{port}") if port
        digits = port && self.class.percent_decoded(port)
        port = digits.to_i.nonzero? if digits&.match?(/\A\d+\z/)
        port = nil if port == ""
        "#{"#{userinfo.strip}@" if userinfo}#{host}#{":#{port}" if port}"
      end

      # RFC 3986, section 5.2.4, in one pass over the segments: the first one stays, and a ".." with nothing before
      # it to remove stays too. Then Addressable's own step: "/.." leading an absolute path goes, and dots leading
      # a relative one.
      def remove_dot_segments(path)
        first, *rest = path.split("/", -1)
        return +"" unless first

        kept = [first]
        rest.each_with_index do |segment, index|
          closing = index == rest.size - 1
          if segment == "."
            kept << "" if closing
          elsif segment != ".."
            kept << segment
          elsif kept.size == 1
            kept << ".."
          else
            kept[-1] = ""
            kept.pop unless closing
          end
        end
        normalized = kept.join("/")
        return normalized.sub(LEADING_DOTS, "") unless normalized.start_with?("/")
        return "/" if normalized == "/.."

        normalized.start_with?("/../") ? normalized.delete_prefix("/..") : normalized
      end
    end
  end
end
