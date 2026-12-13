# frozen_string_literal: true

module Gamba
  # Where a language breaks its words, by Liang's algorithm over the TeX patterns of hyph-utf8 in data/hyphenation,
  # each read on first use: soft hyphens put there let a line break inside a word.
  class Hyphenation
    DIRECTORY = File.join(Prawn::DATADIR, "hyphenation")
    FILE_BY_LANGUAGE = {"de" => "de-1996", "en" => "en-us", "es" => "es", "fr" => "fr", "it" => "it", "nl" => "nl"}.freeze
    # A word is not broken inside a number, an address, a path or a name hyphenated already: it neither touches
    # these, nor starts after a full stop or hyphen, nor ends before one followed by more of it.
    JOINED = '\p{L}\p{M}\p{N}@/\\\\_\u00AD'
    # Words seen, kept so a paragraph wrapped again costs no lookups; emptied past this many, which bounds memory.
    MAX_CACHED_WORDS = 50_000
    NO_BREAKS = [].freeze
    LOAD_LOCK = Mutex.new

    @by_language = {}

    class << self
      def languages
        FILE_BY_LANGUAGE.keys
      end

      # Whether patterns ship for this BCP 47 tag's language: "fr-CA" is French.
      def supports?(language)
        FILE_BY_LANGUAGE.key?(primary(language))
      end

      def for(language)
        file = FILE_BY_LANGUAGE[primary(language)]
        raise ArgumentError, "hyphenate is #{language.inspect}: give one of #{languages.map(&:inspect).join(", ")}, or a tag such as \"en-GB\"" unless file

        LOAD_LOCK.synchronize { @by_language[file] ||= new(File.join(DIRECTORY, "hyph-#{file}.tex")) }
      end

      private

      def primary(language)
        language.split("-", 2).first&.downcase if language.is_a?(String)
      end
    end

    attr_reader :left_minimum, :right_minimum

    def initialize(path)
      source = File.read(path, encoding: ::Encoding::UTF_8)
      minimums = source.match(/typesetting:\s*%\s*left:\s*(\d+)\s*%\s*right:\s*(\d+)/)
      @left_minimum = Integer(minimums[1])
      @right_minimum = Integer(minimums[2])
      source = source.gsub(/%.*$/, "")
      @points_by_pattern = {}
      source[/\\patterns\{([^}]*)\}/, 1].split.each { |pattern| add_pattern(pattern) }
      @longest_pattern = @points_by_pattern.keys.map(&:length).max
      @breaks_by_word = {}
      source[/\\hyphenation\{([^}]*)\}/, 1]&.split&.each { |word| @breaks_by_word[word.delete("-")] = exception_breaks(word) }
      @exceptions = @breaks_by_word.dup.freeze
      apostrophes = "'’" if @points_by_pattern.keys.any? { _1.include?("'") }
      @word_pattern = /(?<![#{JOINED}.-])[\p{L}\p{M}](?:[\p{L}\p{M}#{apostrophes}]*[\p{L}\p{M}])?(?![#{JOINED}]|[.:-][\p{L}\p{N}])/
    end

    # The text with a soft hyphen at each place its words may break. Text in another encoding than UTF-8, unless
    # it is plain ASCII (a Symbol's name is US-ASCII), is left as it is, for the font to raise on as it would.
    def hyphenate(text)
      source = (text.encoding != ::Encoding::UTF_8 && text.ascii_only?) ? text.dup.force_encoding(::Encoding::UTF_8) : text
      return text unless source.encoding == ::Encoding::UTF_8 && source.valid_encoding?

      hyphenated = source.gsub(@word_pattern) { |word| hyphenate_word(word) }
      (source.equal?(text) || hyphenated != source) ? hyphenated : text
    end

    # The indices of the characters a word may break before.
    def breaks(word)
      return NO_BREAKS if word.length < @left_minimum + @right_minimum

      key = word.downcase
      key = key.tr("’", "'") if key.include?("’")
      return NO_BREAKS unless key.length == word.length

      @breaks_by_word.replace(@exceptions) if @breaks_by_word.size > MAX_CACHED_WORDS
      @breaks_by_word[key] ||= liang_breaks(key).freeze
    end

    private

    def hyphenate_word(word)
      return hyphenate_decomposed_word(word) if word.match?(/\p{M}/)

      indices = breaks(word)
      return word if indices.empty?

      hyphenated = +""
      start = 0
      indices.each do |index|
        hyphenated << word[start...index] << Prawn::Text::SHY
        start = index
      end
      hyphenated << word[start..]
    end

    # Patterns spell their letters composed: a word with combining marks is looked up composed, and broken between
    # its graphemes only. One whose graphemes do not each compose to a letter is left whole.
    def hyphenate_decomposed_word(word)
      graphemes = word.grapheme_clusters
      composed = word.unicode_normalize(:nfc)
      return word unless composed.length == graphemes.length

      indices = breaks(composed)
      return word if indices.empty?

      graphemes.each_with_index.map { |grapheme, index| indices.include?(index) ? Prawn::Text::SHY + grapheme : grapheme }.join
    end

    # "1ba4" holds the points 1, 0 and 4 around its letters "ba", packed in bytes: a German set holds 36,000 patterns.
    def add_pattern(pattern)
      points = String.new("\0", encoding: ::Encoding::BINARY)
      pattern.each_byte do |byte|
        if byte.between?(48, 57)
          points.setbyte(-1, byte - 48)
        elsif byte < 0x80 || byte >= 0xC0 # the first byte of a letter in UTF-8
          points << 0
        end
      end
      @points_by_pattern[pattern.delete("0-9")] = points
    end

    def exception_breaks(word)
      length = word.delete("-").length
      indices = []
      word.split("-")[0...-1].each { |part| indices << (indices.last || 0) + part.length }
      indices.select { |index| index >= @left_minimum && length - index >= @right_minimum }.freeze
    end

    # Liang: the highest point every pattern found in the word gives each gap between its letters, the word framed by
    # dots for patterns that only match at its edges; an odd one allows a break.
    def liang_breaks(word)
      framed = ".#{word}."
      points = Array.new(framed.length + 1, 0)
      framed.length.times do |start|
        last = [start + @longest_pattern, framed.length].min
        (start + 1..last).each do |finish|
          pattern_points = @points_by_pattern[framed[start...finish]] or next
          position = start
          pattern_points.each_byte do |point|
            points[position] = point if point > points[position]
            position += 1
          end
        end
      end
      (@left_minimum..(word.length - @right_minimum)).select { |index| points[index + 1].odd? }
    end
  end
end
