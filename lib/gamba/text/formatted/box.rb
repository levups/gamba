# frozen_string_literal: true

module Gamba
  module Prawn
    module Text
      module Formatted
        # Formatted text laid out in a rectangle: wrapped, aligned, shrunk or truncated to fit, possibly rotated.
        class Box
          include Wrap

          VALID_OPTIONS = (Text::VALID_OPTIONS + %i[
            at height width align valign rotate rotate_around overflow min_font_size disable_wrap_by_char leading
            character_spacing mode single_line document direction fallback_fonts draw_text_callback hyphenate
          ]).freeze
          DEFAULT_MINIMUM_FONT_SIZE = 5
          SHRINK_STEP = 0.5

          attr_reader :text, :at, :line_height, :ascender, :descender, :leading
          # With direction: :auto, the paragraph this box goes on with, as the box before it resolved it: its first
          # letter may contradict it, and its embeddings may have started there.
          attr_writer :continued_paragraph

          # Modules every new box of this class extends itself with: a subclass starts with its parent's.
          def self.extensions
            @extensions ||= []
          end

          def self.inherited(subclass)
            super
            subclass.extensions.concat(extensions)
          end

          def initialize(formatted_text, options = {})
            @inked = false
            self.class.extensions.reverse_each { extend(_1) }
            Prawn.verify_options(valid_options, options)
            options = options.dup
            @overflow = options[:overflow] || :truncate
            @disable_wrap_by_char = options[:disable_wrap_by_char]
            @original_array = formatted_text
            @text = nil
            @document = options[:document]
            @direction = options[:direction] || @document.text_direction
            @fallback_fonts = options[:fallback_fonts] || @document.fallback_fonts
            @hyphenation = hyphenation(options[:hyphenate])
            @at = (options[:at] || [@document.bounds.left, @document.bounds.top]).dup
            @width = options[:width] || (@document.bounds.right - @at[0])
            @height = options[:height] || default_height
            @align = options[:align] || ((@direction == :rtl) ? :right : :left)
            @auto_align = options[:align].nil? && @direction == :auto
            @line_direction = @direction
            @vertical_align = options[:valign] || :top
            @leading = options[:leading] || @document.default_leading
            @character_spacing = options[:character_spacing] || @document.character_spacing
            @mode = options[:mode] || @document.text_rendering_mode
            @mode = :fill if @mode == :unknown
            @rotate = options[:rotate] || 0
            @rotate_around = options[:rotate_around] || :upper_left
            @single_line = options[:single_line]
            @draw_text_callback = options[:draw_text_callback]
            if @overflow == :expand
              @height = default_height
              @overflow = :truncate
            end
            @min_font_size = options[:min_font_size] || DEFAULT_MINIMUM_FONT_SIZE
            options[:kerning] = @document.default_kerning? if options[:kerning].nil?
            @options = {kerning: options[:kerning], size: options[:size], style: options[:style]}
            super
          end

          # The paragraph its last line leaves unfinished, for the next box to go on with: nil when that line ends one.
          def unfinished_paragraph
            @bidi_paragraph
          end

          def nothing_printed?
            @nothing_printed
          end

          def everything_printed?
            @everything_printed
          end

          def line_gap
            line_height - (ascender + descender)
          end

          def render(flags = {})
            unprinted_text = []
            @laid_out_lines = flags[:keep_layout] ? [] : nil
            with_text_settings do
              text = normalized_text(flags)
              shrink_to_fit(text) if @overflow == :shrink_to_fit
              process_vertical_alignment(text)
              @inked = true unless flags[:dry_run]
              unprinted_text = (@rotate != 0 && @inked) ? render_rotated(text) : wrap(text)
              @inked = false
            end
            unprinted_text.map { |fragment| fragment.merge(text: @document.font.to_utf8(fragment[:text])) }
          end

          # Whether the lines of a `render(dry_run: true, keep_layout: true)` can be drawn again as they are.
          def layout_reusable?
            !@laid_out_lines.nil? && @everything_printed && @rotate.zero? && @vertical_align == :top &&
              @overflow != :shrink_to_fit && self.class.extensions.empty? && @original_array.none? { _1[:color] }
          end

          # How far below the box's top the baseline of the first line of the last kept layout sits.
          def first_baseline_depth
            -@laid_out_lines.first.first
          end

          # How far below the box's top each line of the last kept layout ends, its descender included.
          def line_bottoms
            @laid_out_lines.map { |baseline_y, _drawn_fragments, descender| descender - baseline_y }
          end

          # How wide each line of the last kept layout is: as drawn, or as wrapped when that is wider, so that a box
          # this wide wraps none of them.
          def line_widths
            @laid_out_lines.map do |_baseline_y, drawn_fragments, _descender, wrapped_width|
              [drawn_fragments.empty? ? 0 : drawn_fragments.first[2], wrapped_width || 0].max
            end
          end

          # Draws, with its top left corner at `at`, the lines the last kept layout wrapped, without wrapping them again.
          def render_laid_out(at)
            @at = at.dup
            with_text_settings do
              @inked = true
              @laid_out_lines.each do |baseline_y, drawn_fragments, _descender, _wrapped_width, align, line_direction|
                @baseline_y = baseline_y
                @align = align
                @line_direction = line_direction
                drawn_fragments.each { format_and_draw_fragment(*_1) }
              end
              @inked = false
            end
          end

          def available_width
            @width
          end

          def height
            return 0 if @baseline_y.nil? || @descender.nil?

            (@baseline_y - @descender).abs
          end

          def draw_fragment(fragment, accumulated_width = 0, line_width = 0, word_spacing = 0)
            x =
              case @align
              when :left then @at[0]
              when :center then @at[0] + (@width * 0.5) - (line_width * 0.5)
              when :right then @at[0] + @width - line_width
              when :justify then justified_line_left(line_width, word_spacing)
              else raise ArgumentError, "align must be one of :left, :right, :center or :justify symbols"
              end
            x += accumulated_width
            y = @at[1] + @baseline_y + fragment.y_offset
            fragment.left = x
            fragment.baseline = y
            return unless @inked

            overlay = @document.debug_overlay
            overlay.baseline(x, fragment.width, y) if overlay && @rotate.zero?
            target = fragment.link || fragment.anchor || fragment.local
            return ink_fragment(fragment, x, y, word_spacing) unless target

            @document.tag_link(target, fragment.logical_text) { ink_fragment(fragment, x, y, word_spacing) }
          end

          def valid_options
            VALID_OPTIONS
          end

          private

          # A justified line fills the box from edge to edge, and its last line sits on its paragraph's side. Prawn's
          # :rtl starts every line where it would sit unjustified, its word spacing then pushing it past the right
          # edge: kept for :rtl, which draws as Prawn does.
          def justified_line_left(line_width, word_spacing)
            return @at[0] if @line_direction == :ltr || (@direction == :auto && word_spacing.positive?)

            @at[0] + @width - line_width
          end

          def ink_fragment(fragment, x, y, word_spacing)
            fragment.callback_objects.each { |callback| callback.render_behind(fragment) if callback.respond_to?(:render_behind) }
            map_soft_hyphen(fragment) if @hyphenation
            @document.word_spacing(word_spacing) do
              if @draw_text_callback
                @draw_text_callback.call(fragment.text, at: [x, y], kerning: @kerning)
              else
                @document.draw_text!(text_with_word_break(fragment), at: [x, y], kerning: @kerning)
              end
            end
            draw_fragment_overlays(fragment)
          end

          # A space past the end of the line, where it paints nothing, for the line's last word and the next one's to
          # read apart. A font without a space glyph would draw .notdef there, which PDF/UA forbids: its words stay
          # joined.
          def text_with_word_break(fragment)
            return fragment.text unless fragment.word_break_after? && @document.font.glyph_present?(" ")

            fragment.text + " "
          end

          def with_text_settings(&)
            @document.save_font do
              @document.character_spacing(@character_spacing) do
                @document.text_rendering_mode(@mode) do
                  process_options
                  @document.font_size(@font_size, &)
                end
              end
            end
          end

          def normalized_text(flags)
            text = normalize_encoding
            text.each { _1.delete(:color) } if flags[:dry_run]
            text
          end

          def original_text
            @original_array.map(&:dup)
          end

          def normalize_encoding
            formatted_text = original_text
            hyphenate(formatted_text) if @hyphenation
            formatted_text = formatted_text.flat_map { fragments_by_fallback_font(_1) } if splits_by_font?
            formatted_text.each do |hash|
              if hash[:font]
                @document.font(hash[:font]) { hash[:text] = @document.font.normalize_encoding(hash[:text]) }
              else
                hash[:text] = @document.font.normalize_encoding(hash[:text])
              end
            end
            formatted_text
          end

          # hyphenate: names a language, or true for the document's lang:.
          def hyphenation(language)
            return unless language

            if language == true
              language = @document.send(:language)
              raise ArgumentError, "hyphenate: true hyphenates in the document's lang:, and it has none: give it lang: \"en\", or hyphenate: \"en\"" unless language
            end
            Hyphenation.for(language)
          end

          # A font that cannot draw a soft hyphen would draw an empty box where its words break: their text is left whole.
          def hyphenate(formatted_text)
            formatted_text.each do |hash|
              font = @document.font
              @document.font(hash[:font]) { font = @document.font } if hash[:font]
              hash[:text] = @hyphenation.hyphenate(hash[:text]) if font.glyph_present?(SHY)
            end
          end

          # A word broken at the end of this fragment's line: a standard font's text extraction reads its soft hyphen
          # as a hyphen unless the font maps it (Fonts::AFM#map_soft_hyphen).
          def map_soft_hyphen(fragment)
            soft_hyphen = fragment.format_state[:normalized_soft_hyphen]
            font = @document.font
            font.map_soft_hyphen if soft_hyphen && font.is_a?(Fonts::AFM) && fragment.text.end_with?(soft_hyphen)
          end

          def splits_by_font?
            !@fallback_fonts.empty?
          end

          def fragments_by_fallback_font(hash)
            original_font = @document.font.family
            fragment_font = hash[:font] || original_font
            fragment_font_style = @arranger.font_style(hash[:styles])
            fragment_font_options = (fragment_font_style == :normal) ? {} : {style: fragment_font_style}
            fallback_fonts = [*@fallback_fonts, fragment_font]

            font_glyph_pairs = []
            marks = @direction == :auto && Bidi.utf8(hash[:text])&.match?(Bidi::FORMATTING_CHARACTERS)
            @document.save_font do
              own_font = @document.font
              hash[:text].each_char do |character|
                if marks && Bidi::FORMATTING_CHARACTERS.match?(Bidi.utf8(character).to_s)
                  previous = font_glyph_pairs.empty? ? [] : [font_glyph_pairs.last.first]
                  candidates = [*previous, fragment_font, *@fallback_fonts].uniq
                  index = candidates.index { |font| unicode_font?(font, own_font, fragment_font_options) }
                end
                font_glyph_pairs << [index ? candidates[index] : font_for_glyph(character, fragment_font, fallback_fonts.dup, fragment_font_options), character]
              end
            end
            font_glyph_pairs.each { |pair| pair[0] = nil if pair[0] == original_font } if hash[:font].nil?

            fragments = []
            current_font = nil
            font_glyph_pairs.each do |font, character|
              if font != current_font || fragments.empty?
                current_font = font
                fragment = hash.merge(text: character)
                fragment[:font] = font unless font.nil?
                fragments << fragment
              else
                fragments.last[:text] += character
              end
            end
            fragments
          end

          # With direction: :auto, a directional formatting character steers the order and is never drawn: any
          # Unicode font holds it, the one before it first. A built-in font cannot encode it. A nil font is the
          # text's own, which has no family for another font to follow it by.
          def unicode_font?(font, own_font, options)
            return own_font.unicode? if font.nil?

            unicode = false
            @document.font(font, options) { unicode = @document.font.unicode? }
            unicode
          end

          def font_for_glyph(character, current_font, fallback_fonts, current_font_options = {})
            loop do
              @document.font(current_font, current_font_options)
              return current_font if fallback_fonts.empty? || @document.font.glyph_present?(character)

              current_font = fallback_fonts.shift
            end
          end

          def move_baseline_down
            if @baseline_y.zero?
              @baseline_y = -@ascender
            else
              @baseline_y -= @line_height + @leading
            end
          end

          def default_height
            frame = @document.bounds
            frame = frame.parent while frame.stretchy? && frame.parent
            @at[1] + @document.bounds.absolute_bottom - frame.absolute_bottom
          end

          def process_vertical_alignment(text)
            return if @vertical_alignment_processed

            @vertical_alignment_processed = true
            return if @vertical_align == :top

            wrap(text)
            case @vertical_align
            when :center then @at[1] -= (@height - height + @descender) * 0.5
            when :bottom then @at[1] -= @height - height
            else raise ArgumentError, "valign must be one of :left, :right or :center symbols"
            end
            @height = height
          end

          def shrink_to_fit(text)
            loop do
              if @disable_wrap_by_char && @font_size > @min_font_size
                begin
                  wrap(text)
                rescue Errors::CannotFit
                  # Too big for a word to fit whole: the next, smaller size may make it fit.
                end
              else
                wrap(text)
              end
              break if @everything_printed || @font_size <= @min_font_size

              @font_size = [@font_size - SHRINK_STEP, @min_font_size].max
              @document.font_size = @font_size
            end
          end

          def process_options
            @document.process_text_options(@options)
            @font_size = @options[:size]
            @kerning = @options[:kerning]
          end

          def render_rotated(text)
            x, y =
              case @rotate_around
              when :center then [@at[0] + (@width * 0.5), @at[1] - (@height * 0.5)]
              when :upper_right then [@at[0] + @width, @at[1]]
              when :lower_right then [@at[0] + @width, @at[1] - @height]
              when :lower_left then [@at[0], @at[1] - @height]
              else [@at[0], @at[1]]
              end
            unprinted_text = ""
            @document.rotate(@rotate, origin: [x, y]) { unprinted_text = wrap(text) }
            unprinted_text
          end

          def draw_fragment_overlays(fragment)
            @document.stroke_line(fragment.underline_points) if fragment.styles.include?(:underline)
            @document.stroke_line(fragment.strikethrough_points) if fragment.styles.include?(:strikethrough)
            draw_link_annotations(fragment)
            fragment.callback_objects.each { |callback| callback.render_in_front(fragment) if callback.respond_to?(:render_in_front) }
          end

          def draw_link_annotations(fragment)
            if fragment.link
              @document.link_annotation(fragment.absolute_bounding_box, Border: [0, 0, 0],
                A: {Type: :Action, S: :URI, URI: PDF::Core::LiteralString.new(fragment.link)})
            end
            @document.link_annotation(fragment.absolute_bounding_box, Border: [0, 0, 0], Dest: fragment.anchor) if fragment.anchor
            return unless fragment.local

            @document.link_annotation(fragment.absolute_bounding_box, Border: [0, 0, 0],
              A: {Type: :Action, S: :Launch, F: PDF::Core::LiteralString.new(fragment.local), NewWindow: true})
          end
        end
      end
    end
  end
end
