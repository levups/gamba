# frozen_string_literal: true

require_relative "automatic_fallback"

module Gamba
  # Boxes described first, measured, then placed: a stack puts its children one under the other and breaks pages
  # between them, a row puts them side by side on one page.
  module Layout
    FIT_TOLERANCE_POINTS = Prawn::FLOAT_PRECISION
    # Prawn's text box lets a line run 0.0001 pt past its height, and a table measures 0.001 pt of slack.
    FIXED_HEIGHT_TOLERANCE_POINTS = 0.002
    MEASURING_HEIGHT_POINTS = 100_000_000

    # The top of the next box on the current page, in absolute coordinates.
    class Cursor
      attr_accessor :y
      attr_writer :opening

      def initialize(prawn)
        @prawn = prawn
        @y = prawn.y
        @page_top = prawn.bounds.absolute_top
      end

      def remaining
        bounds = @prawn.bounds
        y - (bounds.stretchy? ? @prawn.margin_box.absolute_bottom : bounds.absolute_bottom)
      end

      def fits?(height)
        height <= remaining + FIT_TOLERANCE_POINTS
      end

      def at_page_top?
        y == @page_top
      end

      def page_number
        @prawn.page_number
      end

      # Whether the next box opens its page: above it are only the top padding of the stacks holding it and the
      # boxes kept with it.
      def opening?
        @opening || at_page_top?
      end

      # What a box has from the top of a page.
      def page_height
        bounds = @prawn.bounds
        @page_top - (bounds.stretchy? ? @prawn.margin_box.absolute_bottom : bounds.absolute_bottom)
      end

      def next_page
        @prawn.bounds.move_past_bottom
        @page_top = @y = @prawn.y
      end

      # Flows a decorated stack's children within its bounds, which keep its padding clear on every page.
      def within(bounds)
        @prawn.bounds = bounds
        @page_top = bounds.absolute_top
        yield
      ensure
        @prawn.bounds = bounds.outer
        @page_top = @prawn.bounds.absolute_top
      end
    end

    # The bounds a stack's children flow in across pages, within those of what holds the stack. Text and tables
    # break pages through them, so a stack sees every break of its children, however deep.
    class FlowingBounds < Prawn::Document::BoundingBox
      def initialize(prawn)
        parent = prawn.bounds
        super(prawn, parent, [parent.absolute_left, parent.absolute_top], width: parent.width, height: 0)
        # The margin box is made anew on each page: bounds within it follow the current one.
        @within_margins = parent.equal?(prawn.margin_box)
      end

      def outer
        @within_margins ? @document.margin_box : @parent
      end

      def absolute_left
        outer.absolute_left + total_left_padding
      end

      def width
        outer.width - total_left_padding - total_right_padding
      end

      def absolute_bottom
        outer_bottom
      end

      def height
        absolute_top - absolute_bottom
      end

      def stretchy?
        false
      end

      private

      def outer_bottom
        outer.stretchy? ? @document.margin_box.absolute_bottom : outer.absolute_bottom
      end
    end

    # The bounds of a stack's children after its header: each page they go on to starts with the header drawn
    # again, as an artifact, and they flow on below it, as a table's rows do below its header row.
    class HeaderBounds < FlowingBounds
      def initialize(prawn, header, left, width, gap, bookmarks)
        super(prawn)
        @header = header
        @left = left
        @header_width = width
        @header_height = header.height(prawn, width) + gap
        @bookmarks = bookmarks
      end

      def absolute_top
        outer.absolute_top - @header_height
      end

      def move_past_bottom
        outer.move_past_bottom
        @document.tag_artifact(:Pagination, :Header) do
          @document.save_graphics_state { paint_header }
        end
        @document.y = absolute_top
      end

      private

      # Its headings are in the outline once, where the stack starts.
      def paint_header
        return draw_header unless @bookmarks

        @bookmarks.paused { draw_header }
      end

      def draw_header
        @document.debug_overlay&.outline(@left, outer.absolute_top, @header_width, @header.height(@document, @header_width))
        @header.paint(@document, @left, outer.absolute_top, @header_width)
      end
    end

    # The bounds of a stack with a background or a border while it flows across pages: its padding kept clear at
    # the top and the bottom of each page, its decoration drawn on each page beneath what that page holds of it,
    # as CSS's box-decoration-break: clone does. Each break closes the stack's part on one page and opens it on the
    # next.
    class DecoratedBounds < FlowingBounds
      def initialize(prawn, stack, left, width, padding_top, padding_bottom)
        super(prawn)
        @stack = stack
        @left = left
        @box_width = width
        @padding_top = padding_top
        @padding_bottom = padding_bottom
      end

      def absolute_top
        outer.absolute_top - @padding_top
      end

      def absolute_bottom
        outer_bottom + @padding_bottom
      end

      # The stack's part on this page reaches down to the bottom of what holds it, and its next part starts at the
      # top of the next page.
      def move_past_bottom
        end_part(outer_bottom, skip_empty: true)
        outer.move_past_bottom
        start_part(outer.absolute_top)
        @document.y = absolute_top
      end

      # The stack's part on this page starts at top: what is drawn from here is drawn over its decoration.
      def start_part(top)
        @top = top
        @offset = @document.page.content_stream.bytesize
        @annotation_count = annotation_count
        @graphic_state = @document.graphic_state.dup
      end

      # A part holding only form fields adds annotations to its page, no content.
      def end_part(bottom, skip_empty: false)
        return if skip_empty && @document.page.content_stream.bytesize == @offset && annotation_count == @annotation_count

        @stack.decorate_beneath(@document, @offset, @graphic_state, @left, @top, @box_width, @top - bottom)
      end

      private

      def annotation_count
        @document.page.dictionary.data[:Annots]&.size.to_i
      end
    end

    # A box. Its role says what it is to a reader, for tagged PDF: a heading of a level, a paragraph, a list and
    # its items, a table, a figure with its alternative text, or an artifact, which only decorates the page. lang
    # is the language of its text, when it differs from the document's.
    class Node
      OPTIONS = %i[width grow keep_with_next role alt lang].freeze
      ROLES = %i[artifact].freeze
      DEFAULT_ROLE = nil
      KIND = "a box"
      # The standard structure type of each role (ISO 32000-1 §14.8.4).
      STRUCTURE_TYPES = {
        p: :P, h1: :H1, h2: :H2, h3: :H3, h4: :H4, h5: :H5, h6: :H6, list: :L, list_item: :LI, figure: :Figure, table: :Table
      }.freeze

      attr_reader :width, :grow, :keep_with_next, :role, :alt, :lang

      def initialize(width: nil, grow: nil, keep_with_next: false, role: self.class::DEFAULT_ROLE, alt: nil, lang: nil)
        raise ArgumentError, "width and grow exclude each other: a box is as wide as told, or shares what is left" if width && grow
        raise ArgumentError, "width is :fit: only a text is as wide as its words, #{self.class::KIND} takes a width in points" if width == :fit && !is_a?(Text)
        accepted = self.class::ROLES.include?(role) || (role.nil? && !self.class::DEFAULT_ROLE)
        raise ArgumentError, "role is #{role.inspect}#{Gamba::Suggestion.for(role, self.class::ROLES)}: #{self.class::KIND} takes #{self.class::ROLES.map(&:inspect).join(", ")}" unless accepted
        raise ArgumentError, "alt is the alternative text of a figure: give it with role: :figure, not #{role.inspect}" if alt && role != :figure
        alt = Gamba::Tagging.text(alt)
        raise ArgumentError, "alt is #{alt.inspect}: give the text a reader hears in place of the figure" if alt && !Gamba::Tagging.visible_text?(alt)
        check_lang(lang)

        @width = width
        @grow = grow
        @keep_with_next = keep_with_next
        @role = role
        @alt = alt
        @lang = lang
      end

      # A box is measured when it is placed and again by the boxes around it: once per width is enough. room is
      # the height a text that shrinks has to fit in.
      def height(prawn, width, _room = nil)
        (@height_by_width ||= {})[width] ||= measure(prawn, width)
      end

      # How much of the box a container aligns, when it is the last of the content: all of it but for a text.
      def aligned_height(prawn, width, _valign, _room = nil)
        height(prawn, width)
      end

      def shrinks?
        false
      end

      def fit?
        false
      end

      # How wide the box is in a stack or on the page, nil for the whole width: its width unless it is drawn
      # narrower than the box and aligned in it. In a row, its width is its share of the row's.
      def stacked_width
        width
      end

      # The first form field in this box, itself included, nil when it holds none.
      def field
      end

      # The least of this box that can start a page of page_height: all of it, unless it can be split.
      def first_height(prawn, width, _page_height)
        height(prawn, width)
      end

      # Whether the box is kept together but higher than a page, so that it breaks after all.
      def too_high_to_keep?(_prawn, _width, _page_height)
        false
      end

      # What a container or the document calls: in a tagged document, the box flows or is painted within its
      # structure element (Gamba::Tagging), or as an artifact.
      def flow_tagged(prawn, cursor, left, width)
        overlay = prawn.debug_overlay
        return overlay.flow(cursor, left, width) { flow_in_structure(prawn, cursor, left, width) } if overlay

        flow_in_structure(prawn, cursor, left, width)
      end

      def paint_tagged(prawn, left, top, width, stretched_height = nil)
        prawn.debug_overlay&.outline(left, top, width, painted_height(prawn, width, stretched_height))
        return paint_stretched(prawn, left, top, width, stretched_height) unless prawn.tagged?

        tag(prawn) { paint_stretched(prawn, left, top, width, stretched_height) }
      end

      # How high the box is drawn at a place its container chose: a container stretched to a line of a grid is as
      # high as the line.
      def painted_height(prawn, width, stretched_height)
        stretched_height || height(prawn, width)
      end

      # A box that cannot be split goes to the next page when the rest of this one is too short for it.
      def flow(prawn, cursor, left, width)
        height = height(prawn, width)
        cursor.next_page unless cursor.fits?(height) || cursor.at_page_top?
        unless cursor.fits?(height)
          raise Prawn::Errors::CannotFit, "page #{cursor.page_number}: #{description} is #{height.to_f.round(1)} pt high, the page has #{cursor.remaining.to_f.round(1)} pt: it cannot be split"
        end

        paint(prawn, left, cursor.y, width)
        cursor.y -= height
      end

      protected

      # The container the box was added to, whose language its text takes when it has none of its own.
      attr_writer :parent

      # The width the box was given, where width may answer one of its own: a grid's cells take none.
      def given_width
        @width
      end

      def enclosing_lang
        lang || @parent&.enclosing_lang
      end

      private

      # Only a container in a line of a grid is stretched to the line's height, and only a text that shrinks is
      # given the room it shrinks in.
      def paint_stretched(prawn, left, top, width, stretched_height)
        stretched_height ? paint(prawn, left, top, width, stretched_height) : paint(prawn, left, top, width)
      end

      def flow_in_structure(prawn, cursor, left, width)
        return flow(prawn, cursor, left, width) unless prawn.tagged?

        tag(prawn) { flow(prawn, cursor, left, width) }
      end

      def check_lang(lang)
        raise ArgumentError, "lang is #{lang.inspect}: give a language tag, \"fr\" or \"en-GB\"" if lang && !(lang.is_a?(String) && lang.match?(Gamba::Tagging::LANGUAGE_TAG))
      end

      def check_hyphenate(hyphenate)
        return if [nil, true, false].include?(hyphenate) || Hyphenation.supports?(hyphenate)

        raise ArgumentError, "hyphenate is #{hyphenate.inspect}#{Gamba::Suggestion.for(hyphenate, Hyphenation.languages)}: give true, false, or a language among #{Hyphenation.languages.map(&:inspect).join(", ")}"
      end

      # A text or a table cell is hyphenated in its box's own lang:, or else its nearest container's, the :default
      # style's or the document's, unless hyphenate: false. A language no patterns ship for leaves it whole: only
      # hyphenate: true with a lang: of the box's own, or no language at all, raises.
      def hyphenation_language(prawn, hyphenate, default_lang: nil)
        return hyphenate if hyphenate.is_a?(String) || hyphenate == false

        own_lang = @lang
        language = own_lang || @parent&.enclosing_lang || default_lang || prawn.send(:language)
        return language if Hyphenation.supports?(language)
        return if hyphenate != true || (language && !own_lang)

        languages = Hyphenation.languages.map(&:inspect).join(", ")
        if own_lang
          raise ArgumentError, "hyphenate: true hyphenates #{description} in its own lang: #{own_lang.inspect}, and no patterns ship for it: give hyphenate: one among #{languages}"
        end

        raise ArgumentError, "hyphenate: true hyphenates #{description} in its language, and it has none: neither it, its containers, the :default style " \
          "nor the document has a lang:; give one, or hyphenate: one among #{languages}"
      end

      def relative(prawn, left, top)
        [left - prawn.bounds.absolute_left, top - prawn.bounds.absolute_bottom]
      end

      # What an error calls the box, and its role when it was given one.
      def with_role(description)
        (role && role != self.class::DEFAULT_ROLE) ? "#{description} (role #{role.inspect})" : description
      end

      # Without a role, a box makes no element unless it says its language; a list item's content goes in its body,
      # but for its label.
      def tag(prawn, &)
        return prawn.tag_artifact(&) if role == :artifact
        return (lang ? prawn.tag_structure(:Div, Lang: lang, &) : yield) if role.nil?
        return prawn.tag_list_label(Lang: lang) { tag_body(prawn, &) } if role == :list_label

        prawn.tag_structure(STRUCTURE_TYPES.fetch(role), Alt: alt, Lang: lang, A: list_attributes) do
          next prawn.tag_structure(:LBody) { tag_body(prawn, &) } if role == :list_item

          tag_body(prawn, &)
        end
      end

      # A box that draws content marks it as its element's.
      def tag_body(prawn, &)
        prawn.tag_content(&)
      end

      # Only a list numbers its items.
      def list_attributes
      end
    end

    # A paragraph: its lines fill the page and the rest goes on to the next ones, never leaving fewer than
    # `orphans` lines at the bottom of a page nor fewer than `widows` at the top of the next.
    class Text < Node
      DEFAULT_WIDOWS = 2
      DEFAULT_ORPHANS = 2
      HEADINGS = %i[h1 h2 h3 h4 h5 h6].freeze
      ROLES = (%i[p] + HEADINGS + %i[list_item list_label artifact]).freeze
      DEFAULT_ROLE = :p
      KIND = "a text"

      OVERFLOWS = %i[shrink_to_fit shrink_to_line].freeze
      TRIMS = %i[cap].freeze
      WRAPS = %i[balance].freeze
      # The share of the room a narrower layout leaves that goes to its left, by alignment.
      ALIGNED_SHARES = {left: 0, center: 0.5, right: 1, justify: 0}.freeze
      ORIGIN = [0, 0].freeze
      # Halvings of the width a balanced text is wrapped at: closer than a thousandth of the box.
      BALANCE_STEPS = 10
      # The face of a span's Prawn styles.
      FIRST_SPAN_STYLES = {[] => :normal, [:bold] => :bold, [:italic] => :italic, %i[bold italic] => :bold_italic}.freeze
      SHRINKING_NEEDS_A_HEIGHT = "overflow: :shrink_to_fit shrinks a text to the height of its box: put it in a stack or a row given a height"

      def initialize(fragments:, font:, font_options:, text_options:, widows: DEFAULT_WIDOWS, orphans: DEFAULT_ORPHANS, overflow: nil,
        min_size: nil, bookmarks: nil, hyphenate: nil, trim: nil, style: nil, default_lang: nil, line_height: nil, wrap: nil, prawn: nil, **)
        super(**)
        @prawn = prawn
        raise ArgumentError, "wrap is #{wrap.inspect}#{Gamba::Suggestion.for(wrap, WRAPS)}: accepted wraps are #{WRAPS.map(&:inspect).join(", ")}" unless wrap.nil? || WRAPS.include?(wrap)

        @balance = wrap == :balance
        check_line_height(line_height, text_options, overflow)
        raise ArgumentError, "overflow is #{overflow.inspect}#{Gamba::Suggestion.for(overflow, OVERFLOWS)}: accepted overflows are #{OVERFLOWS.map(&:inspect).join(", ")}" unless overflow.nil? || OVERFLOWS.include?(overflow)
        raise ArgumentError, "trim is #{trim.inspect}#{Gamba::Suggestion.for(trim, TRIMS)}: accepted trims are #{TRIMS.map(&:inspect).join(", ")}" unless trim.nil? || TRIMS.include?(trim)
        raise ArgumentError, "trim: :cap measures a text at one size: it cannot shrink to fit a height, give overflow: :shrink_to_line" if trim && overflow == :shrink_to_fit
        raise ArgumentError, "min_size is #{min_size.inspect}: give a size in points, above 0" if min_size && !(min_size.is_a?(Numeric) && min_size.finite? && min_size.positive?)
        check_hyphenate(hyphenate)
        check_lang(default_lang)

        @bookmarks = bookmarks if HEADINGS.include?(role)
        @fragments = fragments
        @font = font
        @font_options = font_options
        @text_options = text_options
        @widows = lines_option(:widows, widows)
        @orphans = lines_option(:orphans, orphans)
        @shrink_options = {overflow:, min_font_size: min_size}.compact if overflow == :shrink_to_fit
        @line_min_size = min_size || Prawn::Text::Formatted::Box::DEFAULT_MINIMUM_FONT_SIZE if overflow == :shrink_to_line
        @hyphenate = hyphenate
        @trim = trim
        @style = style
        @default_lang = default_lang
        @line_height = line_height
      end

      # Its own lang:, or else the :default style's unless a container gives one: its tag and its hyphenation agree.
      def lang
        super || (@default_lang unless @parent&.enclosing_lang)
      end

      def shrinks?
        !@shrink_options.nil?
      end

      # Told width: :fit, as wide as its widest line unwrapped, as CSS's max-content.
      def width
        return super unless fit?

        @natural_width ||= with_font(@prawn) do
          box = box(@prawn, @fragments, ORIGIN, MEASURING_HEIGHT_POINTS, MEASURING_HEIGHT_POINTS)
          located { box.render(dry_run: true, keep_layout: true) }
          box.line_widths.max
        end
      end

      def fit?
        @width == :fit
      end

      # A text that shrinks is as high as its lines at the size that fits them in room. One trimmed to its capitals
      # runs from their top on its first line to the baseline of its last, as CSS's text-box: trim-both cap alphabetic.
      def height(prawn, width, room = nil)
        return advance(shrunk_box(prawn, width, room)) if room && shrinks?

        natural = super
        return natural unless @trim

        box = laid_out_at(prawn, width)
        box.height - box.descender - trimmed_above(prawn, box, width)
      end

      # A text given room is drawn shrunk to fit it, or else as high as it is, whatever the line it is on.
      def painted_height(prawn, width, room)
        height(prawn, width, room)
      end

      # Prawn's text box aligns a text from the top of its first line to the bottom of its last one, but centres
      # it from the top of its first line to the baseline of its last. A trimmed text aligns as high as it is.
      def aligned_height(prawn, width, valign, room = nil)
        return height(prawn, width) if @trim

        box = (room && shrinks?) ? shrunk_box(prawn, width, room) : measured_box(prawn, width)
        (valign == :center) ? box.height - box.descender : box.height
      end

      # The gap below the last line at the text's own size: no less than once it shrinks.
      def gap_below(prawn, width)
        box = measured_box(prawn, width)
        advance(box) - box.height
      end

      # The lines wrapped to measure the text are drawn as they are, when Prawn's box can draw them again. A text
      # that shrinks is drawn by Prawn's box shrinking it again in the same room.
      def paint(prawn, left, top, width, room = nil)
        top += trimmed_above(prawn, laid_out_at(prawn, width), width) if @trim
        bookmark(prawn, top)
        at = relative(prawn, left, top)
        with_font(prawn) do
          located do
            if room && shrinks?
              box(prawn, @fragments, at, width, room, **@shrink_options).render
            elsif @measured_width == width && reusable?(@measured_box)
              @measured_box.render_laid_out(at)
            else
              box(prawn, @fragments, at, width, MEASURING_HEIGHT_POINTS).render
            end
          end
        end
      end

      def flow(prawn, cursor, left, width)
        return flow_whole(prawn, cursor, left, width) if @trim

        with_font(prawn) do
          fragments = @fragments
          loop do
            at = relative(prawn, left, cursor.y)
            # Measured already, by a box kept with this one: its lines serve again. The rest of a paragraph is
            # measured anew, as it will be drawn: its widows, orphans and fit on the page come from its own lines,
            # not from those it took before the break.
            probe = fragments.equal?(@fragments) ? measured_box(prawn, width) : rest_probe(prawn, fragments, width, cursor)
            height = height_for_this_page(probe, cursor)
            if height.zero?
              cursor.next_page
              next
            end

            bookmark(prawn, cursor.y) if fragments.equal?(@fragments)
            # Most paragraphs fit whole: the lines wrapped to place them are drawn as they are.
            if height == MEASURING_HEIGHT_POINTS && reusable?(probe)
              located { probe.render_laid_out(at) }
              cursor.y -= advance(probe)
              break
            end

            box = box(prawn, fragments, at, width, height)
            unprinted = located { box.render }
            cursor.y -= advance(box)
            break if unprinted.empty?

            fragments = unprinted
            cursor.next_page
          end
        end
      end

      # A page can start with this paragraph's first `orphans` lines, or with all of it when it is shorter. A trimmed
      # text does not break.
      def first_height(prawn, width, _page_height)
        height = height(prawn, width)
        return height if @trim

        bottoms = laid_out_at(prawn, width).line_bottoms
        (bottoms.size <= @orphans) ? height : bottoms[@orphans - 1]
      end

      private

      # A heading is bookmarked where its first line is drawn, under the last heading of a higher level.
      def bookmark(prawn, top)
        @bookmarks&.add(HEADINGS.index(role) + 1, @fragments.map { _1[:text] }.join.split.join(" "), top)
      end

      def check_line_height(line_height, text_options, overflow)
        return unless line_height
        raise ArgumentError, "line_height is #{line_height.inspect}: give a ratio of the size, above 0, such as 1.4" unless line_height.is_a?(Numeric) && line_height.finite? && line_height.positive?
        raise ArgumentError, "line_height and leading exclude each other: the line pitch is told once" if text_options.key?(:leading)
        raise ArgumentError, "line_height is a ratio of the text's size, which overflow: :shrink_to_fit changes: give leading instead" if overflow == :shrink_to_fit
      end

      # CSS's line-height is the whole pitch of a line, Prawn's leading the space added below the font's own height:
      # that of the text's face at its size, or the size it shrank to on one line, as its lines are drawn.
      def line_height_leading(prawn, size)
        size ||= @text_options[:size] || prawn.font_size
        face = prawn.font.family ? prawn.find_font(prawn.font.family, style: @text_options[:style] || :normal) : prawn.font
        (@line_height * size) - face.height_at(size)
      end

      def lines_option(name, lines)
        return lines if lines.is_a?(Integer) && lines >= 1

        raise ArgumentError, "#{name} is #{lines.inspect}: give a number of lines, 1 or more"
      end

      def measure(prawn, width)
        with_font(prawn) do
          @measured_width = width
          @measured_box = laid_out(prawn, @fragments, width)
          advance(@measured_box)
        end
      end

      def measured_box(prawn, width)
        height(prawn, width)
        laid_out_at(prawn, width)
      end

      # The lines wrapped at this width, those measured last when it was the width measured.
      def laid_out_at(prawn, width)
        (@measured_width == width) ? @measured_box : with_font(prawn) { laid_out(prawn, @fragments, width) }
      end

      # How far the top of the capitals sits below the top of the first line: those of its first span, in that span's
      # font, size and weight; at the size it shrank to on one line, at this width.
      def trimmed_above(prawn, box, width)
        first_span = @fragments.first
        style = first_span.key?(:styles) ? FIRST_SPAN_STYLES.fetch(first_span[:styles].sort, :normal) : (@text_options[:style] || :normal)
        capital_height = nil
        with_font(prawn) do
          family = first_span[:font] || prawn.font.family
          face = family ? prawn.find_font(family, style:) : prawn.font
          size = first_span[:size] || line_size(prawn, width) || @text_options[:size] || prawn.font_size
          # Prawn's font_size returns the size it restores, not what its block returns.
          prawn.font_size(size) { capital_height = face.capital_height }
        end
        box.first_baseline_depth - capital_height
      end

      # A trimmed text moves whole to the next page when the rest of this one is too short.
      def flow_whole(prawn, cursor, left, width)
        needed = height(prawn, width)
        unless cursor.fits?(needed)
          raise Prawn::Errors::CannotFit, "page #{cursor.page_number}: #{description} trimmed to its capitals is #{needed.to_f.round(1)} pt high, the page has #{cursor.remaining.to_f.round(1)} pt" if cursor.at_page_top?

          cursor.next_page
        end
        paint(prawn, left, cursor.y, width)
        cursor.y -= needed
      end

      # The text shrunk by Prawn's own loop until it fits in room; one that still does not at its least size raises,
      # where Prawn would cut it.
      def shrunk_box(prawn, width, room)
        (@shrunk_box_by_room ||= {})[[width, room]] ||= with_font(prawn) do
          box = box(prawn, @fragments, ORIGIN, width, room, **@shrink_options)
          begin
            located { box.render(dry_run: true) }
          rescue Prawn::Errors::CannotFit
            # Prawn's loop raises, without trying a smaller size, on a glyph wider than the box: its text_box would too.
            raise Prawn::Errors::CannotFit, "#{description} has a glyph wider than its #{width.round(1)} pt at its own size"
          end
          unless box.everything_printed?
            raise Prawn::Errors::CannotFit, "#{description} does not fit in #{room.round(1)} pt, even shrunk to its least size"
          end

          box
        end
      end

      # The fragments wrapped at this width, with no height to stop them, their lines kept.
      def laid_out(prawn, fragments, width)
        box = box(prawn, fragments, ORIGIN, width, MEASURING_HEIGHT_POINTS)
        located { box.render(dry_run: true, keep_layout: true) }
        box
      end

      # The rest of a paragraph laid out no further than the page after this one: enough to place this page's lines
      # and to count its widows, unless fewer than its widows would be left below them.
      def rest_probe(prawn, fragments, width, cursor)
        probe = box(prawn, fragments, ORIGIN, width, cursor.remaining + cursor.page_height + FIT_TOLERANCE_POINTS)
        located { probe.render(dry_run: true, keep_layout: true) }
        return probe if probe.everything_printed?

        bottoms = probe.line_bottoms
        fitting = bottoms.count { |bottom| bottom <= cursor.remaining + FIT_TOLERANCE_POINTS }
        return probe if fitting.positive? && fitting < bottoms.size && bottoms.size - fitting >= @widows

        laid_out(prawn, fragments, width)
      end

      # The height to give this page's box, 0 when the paragraph moves on to the next page: as many lines as fit,
      # fewer when the rest would leave widows, none when what fits would leave orphans. At the top of a page,
      # a paragraph takes what fits whatever its rules: no other page would do better.
      def height_for_this_page(probe, cursor)
        return MEASURING_HEIGHT_POINTS if cursor.fits?(probe.height)

        bottoms = probe.line_bottoms
        fitting = bottoms.count { |bottom| bottom <= cursor.remaining + FIT_TOLERANCE_POINTS }
        if fitting.zero?
          if cursor.at_page_top?
            raise Prawn::Errors::CannotFit, "page #{cursor.page_number}: #{description} has a line #{bottoms.first.to_f.round(1)} pt high, the page has #{cursor.remaining.to_f.round(1)} pt"
          end

          return 0
        end
        return MEASURING_HEIGHT_POINTS if fitting == bottoms.size
        return bottoms[fitting - 1] if cursor.at_page_top?

        kept = [fitting, bottoms.size - @widows].min
        (kept >= @orphans) ? bottoms[kept - 1] : 0
      end

      def description
        notes = [("style #{@style.inspect}" if @style), ("role #{role.inspect}" unless role == DEFAULT_ROLE)].compact
        # Spans may mix encodings, which joining them as they are would refuse.
        excerpt = @fragments.map { _1[:text].to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace) }.join[0, 30]
        "the text #{excerpt.inspect}#{" (#{notes.join(", ")})" if notes.any?}"
      end

      # Prawn's font answers the font, not what its block returns.
      def with_font(prawn)
        return yield unless @font

        returned = nil
        prawn.font(@font, @font_options) { returned = yield }
        returned
      end

      # What Prawn's text box raises about the text, a glyph no font has or one wider than the box, names it.
      def located
        yield
      rescue Prawn::Errors::IncompatibleStringEncoding, Prawn::Errors::CannotFit => exception
        message = (exception.message == exception.class.name) ? " has a glyph wider than its box" : ": #{exception.message}"
        raise exception.class, "#{description}#{message}", exception.backtrace, cause: nil
      end

      # A balanced text is laid out narrower than its box, then placed in it: its lines are drawn again from there.
      def reusable?(box)
        !@balance && box.layout_reusable?
      end

      def box(prawn, fragments, at, width, height, size: line_size(prawn, width), balance: @balance, **shrink_options)
        if balance
          box_width = width
          width = balanced_width(prawn, fragments, width, size)
          at = [at[0] + ((box_width - width) * ALIGNED_SHARES.fetch(@text_options[:align] || :left)), at[1]]
        end
        line_pitch = @line_height ? {leading: line_height_leading(prawn, size)} : {}
        sized = size ? {size:} : {}
        AutomaticFallback.box(Prawn::Text::Formatted::Box, fragments, {document: prawn, at:, width:, height:, hyphenate: hyphenation_language(prawn, @hyphenate, default_lang: @default_lang),
          **@text_options, **line_pitch, **sized, **shrink_options})
      end

      # With overflow: :shrink_to_line, the size at which none of its lines wraps at this width, half a point at a
      # time as Prawn's shrink_to_fit, down to min_size: there, it wraps.
      def line_size(prawn, width)
        return unless @line_min_size

        (@line_size_by_width ||= {})[width] ||= shrunk_to_line(prawn, width, @text_options[:size] || prawn.font_size)
      end

      def shrunk_to_line(prawn, width, size)
        return size if size <= @line_min_size

        step = Prawn::Text::Formatted::Box::SHRINK_STEP
        # The lines its own breaks make: as many at a smaller size.
        unwrapped_lines = laid_out_lines(prawn, @fragments, MEASURING_HEIGHT_POINTS, size)
        size = [size - step, @line_min_size].max while size > @line_min_size && laid_out_lines(prawn, @fragments, width, size) > unwrapped_lines
        size
      end

      # As CSS's text-wrap: balance, the narrowest width that wraps the text in no more lines than its box does, so
      # that they come out about as wide.
      def balanced_width(prawn, fragments, width, size)
        (@balanced_width_by_width ||= {})[[fragments, width, size]] ||= begin
          line_count = laid_out_lines(prawn, fragments, width, size)
          narrowest = 0
          widest = width
          if line_count > 1
            BALANCE_STEPS.times do
              middle = (narrowest + widest) / 2.0
              (laid_out_lines(prawn, fragments, middle, size) <= line_count) ? widest = middle : narrowest = middle
            end
          end
          widest
        end
      end

      def laid_out_lines(prawn, fragments, width, size)
        box = box(prawn, fragments, ORIGIN, width, MEASURING_HEIGHT_POINTS, size:, balance: false)
        located { box.render(dry_run: true, keep_layout: true) }
        box.line_bottoms.size
      end

      # What Prawn's text moves the cursor by: the lines, and the gap that separates the last one from what follows.
      def advance(box)
        box.height + box.line_gap + box.leading
      end
    end

    # An image as a box: at its own size unless told a width or a height, never wider than its box, and distorted
    # only when told fit: :fill, which stretches it to its width and height as CSS's object-fit: fill.
    class Image < Node
      OPTIONS = (Node::OPTIONS + %i[height align fit]).freeze
      ALIGNMENTS = %i[left center right].freeze
      FITS = %i[contain fill].freeze
      ROLES = %i[figure artifact].freeze
      DEFAULT_ROLE = :figure
      KIND = "an image"

      def initialize(source, height: nil, align: :left, fit: :contain, **)
        raise ArgumentError, "align is #{align.inspect}#{Gamba::Suggestion.for(align, ALIGNMENTS)}: accepted alignments are #{ALIGNMENTS.map(&:inspect).join(", ")}" unless ALIGNMENTS.include?(align)
        raise ArgumentError, "fit is #{fit.inspect}#{Gamba::Suggestion.for(fit, FITS)}: accepted fits are #{FITS.map(&:inspect).join(", ")}" unless FITS.include?(fit)

        super(**)
        raise ArgumentError, "fit: :fill stretches #{self.class::KIND} to a width and a height: give both" if fit == :fill && !(width && height)

        @source = source
        @height = height
        @align = align
        @fit = fit
      end

      def paint(prawn, left, top, width)
        image_width, image_height = size(prawn, width)
        offset = {left: 0, center: (width - image_width) / 2.0, right: width - image_width}.fetch(@align)
        prawn.embed_image(*image(prawn), at: relative(prawn, left + offset, top), width: image_width, height: image_height)
      end

      # Its width is the size it is drawn at: it takes the whole width, to be aligned in it.
      def stacked_width
        nil
      end

      private

      def measure(prawn, width)
        size(prawn, width).last
      end

      def description
        name = source_name
        return with_role("the image #{name}") if name

        with_role(@source.is_a?(String) ? "an image (#{@source.bytesize} bytes)" : "an image")
      end

      # Its path or file name. A String is a path when it is UTF-8 text without a NUL byte; otherwise it holds the
      # image's bytes, and has none.
      def source_name
        if @source.respond_to?(:to_path) then @source.to_path
        elsif @source.respond_to?(:filename) then @source.filename.to_s # an Active Storage attachment
        elsif @source.is_a?(String) && path?(@source) then @source
        end
      end

      def path?(string)
        string.dup.force_encoding(Encoding::UTF_8).valid_encoding? && !string.include?("\0")
      end

      def image(prawn)
        @image ||= prawn.build_image_object(@source)
      rescue Prawn::Errors::UnsupportedImageType, Prawn::Images::JPG::FormatError, ArgumentError => exception
        message = if !exception.is_a?(ArgumentError) || !(@source.is_a?(String) || @source.is_a?(Pathname)) then ": #{exception.message}"
        elsif !source_name then " is not a path: give the image's path, or its bytes in an IO such as StringIO.new(bytes)"
        elsif !File.file?(source_name) then " is not found"
        else ": #{exception.message}"
        end
        raise exception.class, "#{description}#{message}", exception.backtrace, cause: nil
      end

      def size(prawn, available_width)
        return [[width, available_width].min, @height] if @fit == :fill

        info = image(prawn).last
        ratio = info.width / info.height.to_f
        image_width = @height ? @height * ratio : (width || info.width)
        image_width = [image_width, available_width].min
        [image_width, image_width / ratio]
      end
    end

    # A page of another PDF as a box, sized and aligned as an image is.
    class PdfPage < Image
      def initialize(source, page: 1, **)
        super(source, **)
        @page = page
      end

      private

      def description
        with_role("a PDF page")
      end

      def image(prawn)
        @image ||= prawn.build_pdf_page_object(@source, @page)
      rescue Prawn::Errors::MalformedPDF, Prawn::Errors::EncryptedPDF, ArgumentError => exception
        raise exception.class, "#{description}: #{exception.message}", exception.backtrace, cause: nil
      end
    end

    # A QR code or a DataMatrix as a box: size wide, its quiet zone included, or as many points per module as
    # module_size says; never wider than its box.
    class MatrixCode < Node
      OPTIONS = (Node::OPTIONS + %i[size module_size quiet_zone color align]).freeze
      ROLES = Image::ROLES
      DEFAULT_ROLE = :figure
      KIND = "a code"
      # As Prawn draws its codes; color: nil or false draws them so too.
      DEFAULT_COLOR = "000000"

      def initialize(symbol, size: nil, module_size: Prawn::Barcodes::DEFAULT_MODULE_SIZE, quiet_zone: true, color: DEFAULT_COLOR, align: :left, **)
        raise ArgumentError, "align is #{align.inspect}#{Gamba::Suggestion.for(align, Image::ALIGNMENTS)}: accepted alignments are #{Image::ALIGNMENTS.map(&:inspect).join(", ")}" unless Image::ALIGNMENTS.include?(align)
        Styles.check_color(:color, color)

        super(**)
        @symbol = symbol
        @size = size
        @module_size = module_size
        @quiet_zone = quiet_zone
        @color = color || DEFAULT_COLOR
        @align = align
      end

      def paint(prawn, left, top, width)
        size = side(width)
        offset = {left: 0, center: (width - size) / 2.0, right: width - size}.fetch(@align)
        prawn.draw_matrix_code(@symbol, at: relative(prawn, left + offset, top), size:, quiet_zone: @quiet_zone, color: @color)
      end

      private

      def measure(_prawn, width)
        side(width)
      end

      def side(available_width)
        modules = @symbol.size + (@quiet_zone ? 2 * @symbol.quiet_zone : 0)
        [@size || width || (modules * @module_size), available_width].min
      end

      def description
        with_role(@symbol.is_a?(Gamba::Barcodes::QRCode) ? "a QR code" : "a DataMatrix")
      end
    end

    # A linear barcode as a box: as wide as told, quiet zones included, or as many points per module as
    # module_size says; never wider than its box.
    class Barcode < Node
      OPTIONS = (Node::OPTIONS + %i[type module_size height text text_size color quiet_zone align]).freeze
      ROLES = Image::ROLES
      DEFAULT_ROLE = :figure
      KIND = "a barcode"

      def initialize(data, type:, align: :left, **options)
        raise ArgumentError, "align is #{align.inspect}#{Gamba::Suggestion.for(align, Image::ALIGNMENTS)}: accepted alignments are #{Image::ALIGNMENTS.map(&:inspect).join(", ")}" unless Image::ALIGNMENTS.include?(align)
        Styles.check_color(:color, options[:color])

        super(**options.slice(*Node::OPTIONS))
        @symbol = Gamba::Barcodes::Linear.new(data, type:)
        @options = options.except(*Node::OPTIONS)
        @options[:color] = MatrixCode::DEFAULT_COLOR if @options.key?(:color) && !@options[:color]
        @align = align
      end

      def paint(prawn, left, top, width)
        options = drawn(width)
        offset = {left: 0, center: (width - options[:width]) / 2.0, right: width - options[:width]}.fetch(@align)
        prawn.draw_barcode(@symbol, at: relative(prawn, left + offset, top), **options)
      end

      private

      def measure(_prawn, width)
        Prawn::Barcodes.linear_dimensions(@symbol, drawn(width)).last
      end

      # The options to draw it with: its width at most the box's.
      def drawn(available_width)
        natural = Prawn::Barcodes.linear_dimensions(@symbol, {width: width}.compact.merge(@options))[4]
        @options.merge(width: [natural, available_width].min)
      end

      def description
        with_role("a barcode")
      end
    end

    # An SVG as a box, sized and aligned as an image is; given both a width and a height, it fits within them.
    # prawn-svg draws it, loaded on first use, at the size measured here: the SVG's own width and height, or its
    # viewBox, set its proportions. It fetches nothing from the web or the disk unless told.
    class Svg < Node
      DRAWING_OPTIONS = %i[enable_web_requests enable_file_requests_with_root cache_images fallback_font_name color_mode language].freeze
      OPTIONS = (Image::OPTIONS + %i[warnings] + DRAWING_OPTIONS).freeze
      WARNINGS = %i[warn raise ignore].freeze
      ROLES = Image::ROLES
      DEFAULT_ROLE = :figure
      KIND = "an SVG"
      # A String opening with a tag, after a UTF-8 byte order mark and white space, is the SVG itself, not a path.
      MARKUP = /\A(?:\xEF\xBB\xBF)?\s*</n
      MARKUP_PROBE_BYTES = 1024

      def initialize(source, height: nil, align: :left, warnings: :warn, **options)
        raise ArgumentError, "align is #{align.inspect}#{Gamba::Suggestion.for(align, Image::ALIGNMENTS)}: accepted alignments are #{Image::ALIGNMENTS.map(&:inspect).join(", ")}" unless Image::ALIGNMENTS.include?(align)
        raise ArgumentError, "warnings is #{warnings.inspect}#{Gamba::Suggestion.for(warnings, WARNINGS)}: accepted values are #{WARNINGS.map(&:inspect).join(", ")}" unless WARNINGS.include?(warnings)

        super(**options.slice(*Node::OPTIONS))
        {width:, height:}.each do |name, size|
          raise ArgumentError, "#{name} is #{size.inspect}: give a #{name} in points, above 0" if size && !(size.is_a?(Numeric) && size.finite? && size.positive?)
        end
        @source = source
        @height = height
        @align = align
        @warnings = warnings
        @drawing_options = options.slice(*DRAWING_OPTIONS)
      end

      # The SVG's viewBox, made from its width and height when it has none, is drawn into the size measured.
      def paint(prawn, left, top, width)
        svg_width, svg_height = size(prawn, width)
        offset = {left: 0, center: (width - svg_width) / 2.0, right: width - svg_width}.fetch(@align)
        view_box = intrinsic.last
        y = prawn.y
        drawn = prawn.svg(markup, at: relative(prawn, left + offset, top), **@drawing_options) do |document|
          sizing = document.sizing
          sizing.view_box = view_box if view_box
          sizing.document_width = svg_width
          sizing.document_height = svg_height
          document.calculate_sizing
        end
        prawn.y = y
        report(drawn[:warnings])
      rescue Prawn::Errors::PdfAViolation, Prawn::Errors::PdfUaViolation => exception
        raise exception.class, "#{description}: #{exception.message}", exception.backtrace, cause: nil
      end

      # Its width is the size it is drawn at, as an image's: it takes the whole width, to be aligned in it.
      def stacked_width
        nil
      end

      private

      def measure(prawn, width)
        size(prawn, width).last
      end

      def size(_prawn, available_width)
        natural_width, ratio = intrinsic
        svg_width = if width && @height then [width, @height * ratio].min
        elsif @height then @height * ratio
        else width || natural_width || available_width
        end
        svg_width = [svg_width, available_width].min
        [svg_width, svg_width / ratio]
      end

      # [its width in points, when it says one, its width over its height, the viewBox to draw it with when it
      # has none]. A width and a height in absolute units set the proportions; otherwise its viewBox does.
      def intrinsic
        @intrinsic ||= begin
          attributes = root.attributes
          width, height = %w[width height].map { |name| absolute_length(attributes[name]) }
          view_box = view_box(attributes["viewBox"])
          ratio = (width && height) ? width / height : view_box && (view_box[2] / view_box[3])
          unless ratio
            raise ArgumentError, "#{description} has no proportions of its own: give it a viewBox, or a width and a height in absolute units"
          end

          [width || (height && (height * ratio)), ratio, ("0 0 #{width} #{height}" unless view_box)]
        end
      end

      # A length that does not depend on what holds the SVG, in points: 120, 120px or 3cm, not 100% nor auto.
      def absolute_length(value)
        length = value && Prawn::SVG::Length.parse(value.strip)
        points = length&.to_pixels(nil, Prawn::SVG::Properties::EM)
        points if points&.finite? && points.positive?
      end

      def view_box(value)
        return unless value

        numbers = value.strip.split(Prawn::SVG::Elements::COMMA_WSP_REGEXP).map { Float(_1, exception: false) }
        return numbers if numbers.size == 4 && numbers.all? { _1&.finite? } && numbers[2].positive? && numbers[3].positive?

        raise Prawn::SVG::Document::InvalidSVGData, "#{description} has the viewBox #{value.inspect}: give four numbers, a width and a height above 0"
      end

      def root
        require "gamba/svg"
        root = begin
          Prawn::SVG::Document.parse(markup)
        rescue REXML::ParseException => exception
          raise Prawn::SVG::Document::InvalidSVGData, "#{description} is not valid XML: #{exception.message.lines.first.strip}"
        rescue Prawn::SVG::Document::InvalidSVGData => exception
          raise exception.class, "#{description}: #{exception.message}", exception.backtrace, cause: nil
        end
        raise Prawn::SVG::Document::InvalidSVGData, "#{description} holds no element" unless root
        raise Prawn::SVG::Document::InvalidSVGData, "#{description} is a <#{root.name}>, not an <svg>" unless root.name == "svg"

        root
      end

      # A path, a Pathname, an IO, anything answering download, as Active Storage attachments do, or the markup.
      def markup
        @markup ||= if @source.respond_to?(:download) && !@source.respond_to?(:read)
          @source.download
        elsif @source.respond_to?(:read)
          @source.rewind if @source.respond_to?(:rewind)
          @source.read
        elsif @source.is_a?(String) && @source.byteslice(0, MARKUP_PROBE_BYTES).b.match?(MARKUP)
          @source
        else
          path = Pathname.new(@source)
          raise ArgumentError, "#{description} is not found" unless path.file?

          path.binread
        end
      end

      def report(warnings)
        return if warnings.empty? || @warnings == :ignore

        message = "#{description} is drawn without what it could not draw: #{warnings.join("; ")}"
        raise Prawn::SVG::Document::Error, message if @warnings == :raise

        warn "Gamba: #{message}"
      end

      def description
        name = if @source.respond_to?(:to_path) then @source.to_path
        elsif @source.respond_to?(:filename) then @source.filename.to_s # an Active Storage attachment
        elsif @source.is_a?(String) && !@source.byteslice(0, MARKUP_PROBE_BYTES).b.match?(MARKUP) then @source
        end
        with_role(name ? "the SVG #{name}" : "an SVG")
      end
    end

    # A form field (Gamba::Forms) as a box: placed by the layout like any other, the field written where it lands.
    # Fields take no role: a tagged document reads each in a Form element of its own, as Prawn's.
    class Field < Node
      OPTIONS = %i[width grow keep_with_next tooltip].freeze
      ROLES = [].freeze
      KIND = "a form field"
      DEFAULT_SIZE = 10
      # A line of Helvetica as the field's appearance spaces it.
      LEADING = 1.15

      def initialize(name, tooltip: nil, **)
        Gamba::Forms.check_name(name)
        tooltip = Gamba::Forms.tooltip(tooltip)
        super(**)
        check_points(:width, given_width) if given_width
        @name = name
        @tooltip = tooltip
      end

      def paint(prawn, left, top, width)
        prawn.send(:joining_fields) { write(prawn, relative(prawn, left, top), width) }
      end

      def field
        self
      end

      private

      def measure(_prawn, width)
        raise Prawn::Errors::CannotFit, "#{description} has #{width.round(1)} pt of width left: give the boxes beside it less" unless width.positive?

        @height
      end

      def check_points(option, value)
        raise ArgumentError, "#{option} is #{value.inspect}: give a number of points, above 0" unless value.is_a?(Numeric) && value.finite? && value.positive?
      end

      def check_boolean(option, value)
        raise ArgumentError, "#{option} is #{value.inspect}: give true or false" unless [true, false].include?(value)
      end

      # The height given, or that of lines of text at size within the field's padding; one line gets room above
      # and below, as Prawn's examples draw it.
      def field_height(height, size, lines)
        check_points(:size, size)
        check_points(:height, height) if height
        return height if height
        return size * 2 if lines == 1

        (2 * Gamba::Forms::PADDING) + (lines * size * LEADING)
      end

      def description
        "the field #{@name.inspect}"
      end
    end

    # A text field as wide as its box: one line, or three lines with multiline: true, unless given a height.
    class TextField < Field
      OPTIONS = (Field::OPTIONS + %i[height value size multiline password comb max_length font]).freeze
      MULTILINE_LINES = 3

      def initialize(name, height: nil, value: nil, size: DEFAULT_SIZE, multiline: false, password: false, comb: false, max_length: nil, font: nil, **)
        super(name, **)
        raise ArgumentError, "value is #{value.inspect}: give a String" unless value.nil? || value.is_a?(String)

        {multiline:, password:, comb:}.each { |option, setting| check_boolean(option, setting) }
        Gamba::Forms.check_text(value, comb:, max_length:)
        # ISO 32000-1 Table 228: Comb may be set only with Multiline and Password clear.
        raise ArgumentError, "comb takes neither multiline nor password" if comb && (multiline || password)
        @height = field_height(height, size, multiline ? MULTILINE_LINES : 1)
        @options = {value:, size:, multiline:, password:, comb:, max_length:, font:}
      end

      private

      def write(prawn, corner, width)
        prawn.text_field(@name, at: corner, width:, height: @height, tooltip: @tooltip, **@options)
      end
    end

    # A dropdown as wide as its box, one line high; a list box, list: true, as high as its options unless given a
    # height.
    class ChoiceField < Field
      OPTIONS = (Field::OPTIONS + %i[height value size list font]).freeze

      def initialize(name, options:, height: nil, value: nil, size: DEFAULT_SIZE, list: false, font: nil, **)
        super(name, **)
        check_boolean(:list, list)
        Gamba::Forms.check_choice(options, value)
        @height = field_height(height, size, list ? options.size : 1)
        @options = {options:, value:, size:, list:, font:}
      end

      private

      def write(prawn, corner, width)
        prawn.choice_field(@name, at: corner, width:, height: @height, tooltip: @tooltip, **@options)
      end
    end

    # A square field as wide and high as its size, drawn at the left of its box.
    class SquareField < Field
      OPTIONS = (Field::OPTIONS - %i[grow] + %i[size]).freeze
      DEFAULT_SIZE = 12

      def initialize(name, size: DEFAULT_SIZE, **)
        super(name, **)
        check_points(:size, size)
        raise ArgumentError, "width is #{given_width.inspect}: #{description} is #{size} pt wide, give at least that" if given_width && given_width < size

        @height = size
      end

      # Its size, unless told: in a row it takes no more.
      def width
        super || @height
      end

      private

      def measure(prawn, width)
        raise Prawn::Errors::CannotFit, "#{description} is #{@height} pt wide, its box #{width.round(1)} pt: give it more room, or a smaller size" if width < @height - FIT_TOLERANCE_POINTS

        super
      end
    end

    class CheckBox < SquareField
      OPTIONS = (SquareField::OPTIONS + %i[checked]).freeze

      def initialize(name, checked: false, **)
        check_boolean(:checked, checked)

        super(name, **)
        @checked = checked
      end

      private

      def write(prawn, corner, _width)
        prawn.check_box(@name, at: corner, size: @height, checked: @checked, tooltip: @tooltip)
      end
    end

    # One button of the radio buttons named name: those of a name form one field, whatever boxes hold them.
    class RadioButton < SquareField
      OPTIONS = (SquareField::OPTIONS + %i[selected]).freeze

      def initialize(name, value:, selected: false, **)
        raise ArgumentError, "value is #{value.inspect}: give the non-empty String the button sends" unless value.is_a?(String) && !value.empty?
        raise ArgumentError, "value is \"Off\": it names the state of a button turned off, give another" if value == "Off"
        check_boolean(:selected, selected)

        @value = value
        @selected = selected
        super(name, **)
      end

      private

      def write(prawn, corner, _width)
        prawn.send(:add_radio_button, @name, @value, corner, @height, @selected, @tooltip)
      end

      def description
        "the radio button #{@value.inspect} of #{@name.inspect}"
      end
    end

    # What a document and its containers share: the calls that add a box.
    module Builder
      # Rows are hashes, or objects answering the columns' names. The block receives the Prawn::Table before it
      # is laid out, for what the options do not cover: spans, the style of one cell.
      def table(rows, **options, &styling)
        add(Table.new(rows, styling, @styles, **options))
      end

      def image(source, **options)
        Styles.check_options(options, Image::OPTIONS)
        add(Image.new(source, **options))
      end

      def barcode(data, **options)
        Styles.check_options(options, Barcode::OPTIONS)
        add(Barcode.new(data, **options))
      end

      def qr_code(text, level: :m, **options)
        Styles.check_options(options, MatrixCode::OPTIONS)
        add(MatrixCode.new(Gamba::Barcodes::QRCode.new(text, level:), **options))
      end

      def data_matrix(data, **options)
        Styles.check_options(options, MatrixCode::OPTIONS)
        add(MatrixCode.new(Gamba::Barcodes::DataMatrix.new(data), **options))
      end

      # A page of another PDF (a path, an IO or its bytes), from 1, as a box sized like an image.
      def pdf_page(source, page: 1, **options)
        Styles.check_options(options, Image::OPTIONS)
        add(PdfPage.new(source, page:, **options))
      end

      # An SVG (its markup, a path, an IO, or anything answering download) as a box sized like an image.
      def svg(source, **options)
        Styles.check_options(options, Svg::OPTIONS)
        add(Svg.new(source, **options))
      end

      # Form fields a reader fills in (Gamba::Forms), placed like any box: see Prawn::Document#text_field and the
      # others for what each takes. A text field and a choice are as wide as their box, a check box and a radio
      # button as their size.
      def text_field(name, **options)
        Styles.check_options(options, TextField::OPTIONS)
        add(TextField.new(name, **options))
      end

      def check_box(name, **options)
        Styles.check_options(options, CheckBox::OPTIONS)
        add(CheckBox.new(name, **options))
      end

      # One button of the radio buttons name, sending value: buttons of one name form one field, in any boxes.
      def radio_button(name, value:, **options)
        Styles.check_options(options, RadioButton::OPTIONS)
        add(RadioButton.new(name, value:, **options))
      end

      # A dropdown of options, or a list box with list: true.
      def choice_field(name, options:, **settings)
        Styles.check_options(settings, ChoiceField::OPTIONS)
        add(ChoiceField.new(name, options:, **settings))
      end

      def stack(**options)
        container = Stack.new(@styles, **options)
        yield container
        add(container)
      end

      def row(**options)
        container = Row.new(@styles, **options)
        yield container
        add(container)
      end

      # Cells side by side, `columns` to a line, all as wide; a line is as high as its tallest cell.
      def grid(columns:, **options)
        container = Grid.new(@styles, columns:, **options)
        yield container
        add(container)
      end

      # Children spread over count columns, as even as can be, each child whole.
      def columns(count:, **options)
        container = Columns.new(@styles, count:, **options)
        yield container
        add(container)
      end

      # Draws anything that answers call(builder): a document is made of small objects, each tested alone.
      def draw(component)
        component.call(self)
        self
      end
    end

    class Container < Node
      include Builder

      OPTIONS = (Node::OPTIONS + %i[height min_height valign gap padding background border_width border_color radius numbering]).freeze
      DEFAULT_BORDER_COLOR = "000000"
      # The share of the room left by the content that goes above it, by vertical alignment.
      VERTICAL_SHARES = {top: 0, center: 0.5, bottom: 1}.freeze
      VALIGNS = VERTICAL_SHARES.keys.freeze
      # Without a role, a container only groups its children.
      ROLES = %i[list list_item figure artifact].freeze
      KIND = "a container"
      # The ListNumbering of a list's labels (ISO 32000-1 §14.8.5.5, Table 347): what an ordered list numbers its
      # items with, or the bullet of an unordered one.
      LIST_NUMBERINGS = {
        decimal: :Decimal, upper_roman: :UpperRoman, lower_roman: :LowerRoman, upper_alpha: :UpperAlpha, lower_alpha: :LowerAlpha,
        disc: :Disc, circle: :Circle, square: :Square, none: :None
      }.freeze

      def initialize(styles, height: nil, min_height: nil, valign: :top, gap: 0, padding: 0, background: nil, border_width: nil, border_color: nil, radius: nil,
        numbering: nil, **)
        super(**)
        check_numbering(numbering)
        raise ArgumentError, "height is #{height.inspect}: give a height in points, above 0" if height && !(height.is_a?(Numeric) && height.finite? && height.positive?)
        raise ArgumentError, "min_height is #{min_height.inspect}: give a height in points, above 0" if min_height && !(min_height.is_a?(Numeric) && min_height.finite? && min_height.positive?)
        raise ArgumentError, "height and min_height exclude each other: a box keeps its height, or grows past its least one" if height && min_height
        valigns = self.class::VALIGNS
        raise ArgumentError, "valign is #{valign.inspect}#{Gamba::Suggestion.for(valign, valigns)}: accepted alignments are #{valigns.map(&:inspect).join(", ")}" unless valigns.include?(valign)
        raise ArgumentError, "radius is #{radius.inspect}: give a radius in points, 0 or more" if radius && !(radius.is_a?(Numeric) && radius.finite? && !radius.negative?)

        @styles = styles
        @fixed_height = height
        @min_height = min_height
        @valign = valign
        @gap = gap
        @padding_top, @padding_right, @padding_bottom, @padding_left = edges(padding)
        if height && @padding_top + @padding_bottom >= height
          raise ArgumentError, "padding leaves no room in a height of #{height} pt: its top and bottom are #{@padding_top + @padding_bottom} pt"
        end
        Styles.check_color(:background, background)
        Styles.check_color(:border_color, border_color)
        @background = background
        @border_width = border_width || (0.5 if border_color)
        @border_color = border_color || DEFAULT_BORDER_COLOR
        @radius = radius
        @numbering = numbering
        @children = []
      end

      def field
        @children.lazy.filter_map(&:field).first
      end

      def text(content, style: nil, width: nil, grow: nil, **attributes)
        add(Text.new(width:, grow:, prawn: @styles.prawn, **@styles.text_arguments(content, style, attributes)))
      end

      # Draws the decoration under what the page's content stream holds from offset on, in the graphic state the
      # stream was in there.
      def decorate_beneath(prawn, offset, graphic_state, left, top, width, height)
        stream = prawn.page.content_stream
        start = stream.bytesize
        decorate(prawn, left, top, width, height, graphic_state)
        decoration = stream.slice!(start..)
        stream.insert(offset, decoration)
        prawn.debug_overlay&.inserted(offset, decoration.bytesize)
      end

      # Its decoration's height: told, stretched to a line of a grid, its min_height, or else its content's.
      def painted_height(prawn, width, stretched_height)
        box_height(prawn, width, stretched_height) || height(prawn, width)
      end

      private

      def add(node)
        raise ArgumentError, Text::SHRINKING_NEEDS_A_HEIGHT if node.shrinks? && !@fixed_height

        node.parent = self
        @children << node
        self
      end

      def decorated?
        @background || @border_width
      end

      def decorate(prawn, left, top, width, height, graphic_state = nil)
        return unless decorated?

        prawn.tag_artifact do
          prawn.save_graphics_state(graphic_state) do
            corner = relative(prawn, left, top)
            # A radius above half the box's shorter side would cross the opposite corner's curve: it is cut there,
            # as CSS does. A box with no height has no corner to round: Prawn's path would divide by zero.
            radius = [@radius, width / 2.0, height / 2.0].min if @radius
            next decorate_rounded(prawn, corner, width, height, radius) if radius&.positive?

            if @background
              prawn.fill_color(@background)
              prawn.fill_rectangle(corner, width, height)
            end
            if @border_width
              prawn.line_width(@border_width)
              prawn.stroke_color(@border_color)
              prawn.stroke_rectangle(corner, width, height)
            end
          end
        end
      end

      # One path filled and stroked, as Prawn's fill_and_stroke_rounded_rectangle draws it.
      def decorate_rounded(prawn, corner, width, height, radius)
        prawn.fill_color(@background) if @background
        if @border_width
          prawn.line_width(@border_width)
          prawn.stroke_color(@border_color)
        end
        operation = if @background && @border_width then :fill_and_stroke_rounded_rectangle
        elsif @background then :fill_rounded_rectangle
        else :stroke_rounded_rectangle
        end
        prawn.public_send(operation, corner, width, height, radius)
      end

      # A container's element groups its children's.
      def tag_body(_prawn)
        yield
      end

      def list_attributes
        {O: :List, ListNumbering: LIST_NUMBERINGS.fetch(@numbering)} if @numbering
      end

      def check_numbering(numbering)
        return if numbering.nil?

        numberings = LIST_NUMBERINGS.keys
        unless numberings.include?(numbering)
          raise ArgumentError, "numbering is #{numbering.inspect}#{Gamba::Suggestion.for(numbering, numberings)}: accepted numberings are #{numberings.map(&:inspect).join(", ")}"
        end
        raise ArgumentError, "numbering says how a list numbers its items: give it with role: :list, not #{role.inspect}" unless role == :list
      end

      def inner_width(width)
        width - @padding_left - @padding_right
      end

      def inner_height(height)
        height - @padding_top - @padding_bottom
      end

      # The height its content is aligned in: told, stretched to a line of a grid, or its min_height while its
      # content is shorter. Taller, the content fills the box, as it does one without a height.
      def box_height(prawn, width, stretched_height)
        @fixed_height || stretched_height || (@min_height if @min_height && height(prawn, width) <= @min_height)
      end

      def at_least_min_height(height)
        @min_height ? [height, @min_height].max : height
      end

      def vertical_offset(box_height, content_height)
        (inner_height(box_height) - content_height) * VERTICAL_SHARES.fetch(@valign)
      end

      # Content is aligned only in a box given a height or stretched to a line of a grid: elsewhere, it fills it.
      def aligned?(box_height)
        box_height && !%i[top stretch].include?(@valign)
      end

      def check_fixed_height(content_height)
        overflow = content_height - inner_height(@fixed_height)
        return if overflow <= FIXED_HEIGHT_TOLERANCE_POINTS

        raise Prawn::Errors::CannotFit, "#{description} holds #{overflow.round(1)} pt more than its #{@fixed_height} pt let in"
      end

      # CSS's order: one value for the four edges, [vertical, horizontal], or [top, right, bottom, left].
      def edges(padding)
        case padding
        in Numeric then [padding] * 4
        in [Numeric => vertical, Numeric => horizontal] then [vertical, horizontal, vertical, horizontal]
        in [Numeric, Numeric, Numeric, Numeric] then padding
        else raise ArgumentError, "padding is #{padding.inspect}: give one number, [vertical, horizontal] or [top, right, bottom, left]"
        end
      end
    end

    class Stack < Container
      OPTIONS = (Container::OPTIONS + %i[keep_together header]).freeze

      def initialize(styles, **options)
        Styles.check_options(options, OPTIONS)
        @keep_together = options.delete(:keep_together)
        @header = options.delete(:header) { false }
        raise ArgumentError, "header is #{@header.inspect}: give true to draw the first box again at the top of each page the stack goes on to" unless [true, false].include?(@header)

        super
      end

      # In a line of a grid, the background and the border reach down to the bottom of the line, unless the stack
      # has a height of its own.
      def paint(prawn, left, top, width, stretched_height = nil)
        check_header_fields(prawn)
        box_height = box_height(prawn, width, stretched_height)
        decorate(prawn, left, top, width, box_height || height(prawn, width))
        room = shrinking_room(prawn, width)
        child_top = top - @padding_top
        child_top -= vertical_offset(box_height, content_height(prawn, width, @valign, room)) if aligned?(box_height)
        @children.each do |child|
          child_width = child_width(child, width)
          child.paint_tagged(prawn, left + @padding_left, child_top, child_width, (room if child.shrinks?))
          child_top -= child.height(prawn, child_width, room) + @gap
        end
      end

      # A stack breaks pages between its children, and a text among them between its lines; one given a height, or
      # kept together and no higher than a page, moves as one box. One kept together and higher than a page starts
      # a page, unless it opens this one or its start would not fit one anyway, and breaks as if it were not kept.
      # A background or a border is drawn on each page around what it holds of the stack.
      def flow(prawn, cursor, left, width)
        check_header_fields(prawn)
        page_height = cursor.page_height
        return super if moves_whole?(prawn, width, page_height) || (decorated? && cursor.fits?(height(prawn, width)))

        first_part = first_height(prawn, width, page_height)
        if too_high_to_keep?(prawn, width, page_height) && !cursor.opening? && first_part <= page_height + FIT_TOLERANCE_POINTS
          cursor.next_page
        end
        return flow_children(prawn, cursor, left, width) unless decorated?

        cursor.next_page unless cursor.at_page_top? || cursor.fits?(first_part)
        bounds = DecoratedBounds.new(prawn, self, left, width, @padding_top, @padding_bottom)
        bounds.start_part(cursor.y)
        cursor.within(bounds) { flow_children(prawn, cursor, left, width) }
        bounds.end_part(cursor.y)
      end

      # A page can start with the top of this stack's first child, or with its header and the top of the child
      # after it, unless the stack moves as one box. A decorated stack keeps its padding clear on every page: its
      # bottom padding comes with that start, and its children have that much less of a page.
      def first_height(prawn, width, page_height)
        return height(prawn, width) if @children.empty? || moves_whole?(prawn, width, page_height)
        return @padding_top + opening_height(prawn, width, page_height) unless decorated?

        inner_page_height = page_height - @padding_top - @padding_bottom
        @padding_top + opening_height(prawn, width, inner_page_height) + @padding_bottom
      end

      # A stack given a height never breaks: higher than a page, it raises.
      def too_high_to_keep?(prawn, width, page_height)
        @keep_together && !@fixed_height && height(prawn, width) > page_height + FIT_TOLERANCE_POINTS
      end

      private

      def opening_height(prawn, width, page_height)
        first = @children.first
        return first.first_height(prawn, child_width(first, width), page_height) unless repeats_header?

        header_height = first.height(prawn, child_width(first, width)) + @gap
        following = @children[1]
        header_height + following.first_height(prawn, child_width(following, width), page_height - header_height)
      end

      # A header is drawn again only above children that follow it.
      def repeats_header?
        @header && @children.size > 1
      end

      # After the header, the children flow within bounds that draw it again at the top of each page they go on to.
      def flow_children(prawn, cursor, left, width)
        opening = cursor.opening?
        cursor.y -= @padding_top
        if repeats_header?
          bounds = header_bounds(prawn, cursor, left, width)
          flow_child(prawn, cursor, left, width, 0, opening)
          cursor.within(bounds) { (1...@children.size).each { flow_child(prawn, cursor, left, width, _1, opening) } }
        else
          @children.each_index { flow_child(prawn, cursor, left, width, _1, opening) }
        end
        # The bottom padding of a plain stack ends with the page, so that a decorated stack holding it is not drawn
        # past the page. A decorated stack's own is kept clear on every page, and the gap below its last line ends
        # where its padding starts.
        if decorated?
          cursor.y -= cursor.remaining if cursor.remaining.negative?
          cursor.y -= @padding_bottom
        else
          cursor.y -= @padding_bottom.clamp(0, [cursor.remaining, 0].max)
        end
      end

      # The first child opens its page when the stack does; another one when it starts the page, or when the child
      # before is kept with it.
      def flow_child(prawn, cursor, left, width, index, opening)
        child = @children[index]
        cursor.y -= @gap unless index.zero? || cursor.at_page_top?
        keep_with_what_follows(prawn, cursor, width, index)
        cursor.opening = (index.zero? && opening) || (index.positive? && kept_with_next?(index - 1))
        child.flow_tagged(prawn, cursor, left + @padding_left, child_width(child, width))
      end

      # A tagged document reads a header's copies as artifacts, which hold no form field: one in the header raises
      # before the stack is drawn, whether or not it grows to another page.
      def check_header_fields(prawn)
        return unless repeats_header? && prawn.tagged? && (field = @children.first.field)

        raise prawn.send(:tagging_violation), "#{prawn.send(:tagging_standard)} reads a stack's header again on each page as an " \
          "artifact, which holds no form field, and #{field.send(:description)} is in one: place it below the header"
      end

      # A header leaves room on a page for what follows it.
      def header_bounds(prawn, cursor, left, width)
        header = @children.first
        header_width = child_width(header, width)
        header_height = header.height(prawn, header_width) + @gap
        if header_height >= cursor.page_height
          raise Prawn::Errors::CannotFit, "page #{cursor.page_number}: a stack's header is #{header_height.to_f.round(1)} pt high with the gap " \
            "below it, the page has #{cursor.page_height.to_f.round(1)} pt: nothing would fit under it on the next pages"
        end

        HeaderBounds.new(prawn, header, left + @padding_left, header_width, @gap, @styles.bookmarks)
      end

      # A header is kept with the child after it: never alone at the bottom of a page.
      def kept_with_next?(index)
        @children[index].keep_with_next || (index.zero? && repeats_header?)
      end

      # Children kept with the next go to the next page together with the start of the one after them, when this
      # page is too short for all of it and a page is not. One kept but higher than a page ends the chain: only its
      # start goes with them.
      def keep_with_what_follows(prawn, cursor, width, index)
        return if cursor.at_page_top? || (index.positive? && kept_with_next?(index - 1))

        page_height = cursor.page_height
        kept_indexes = (index...@children.size).take_while do |kept_index|
          child = @children[kept_index]
          kept_with_next?(kept_index) && !child.too_high_to_keep?(prawn, child_width(child, width), page_height)
        end
        kept = @children.values_at(*kept_indexes)
        following = @children[index + kept.size]
        return if kept.empty? || following.nil?

        needed = kept.sum { |child| child.height(prawn, child_width(child, width)) + @gap } +
          following.first_height(prawn, child_width(following, width), page_height)
        cursor.next_page if !cursor.fits?(needed) && needed <= page_height + FIT_TOLERANCE_POINTS
      end

      def measure(prawn, width)
        if @fixed_height
          check_fixed_height(content_height(prawn, width, :bottom, shrinking_room(prawn, width)))
          return @fixed_height
        end

        at_least_min_height(@padding_top + @padding_bottom + (@gap * [@children.size - 1, 0].max) +
          @children.sum { |child| child.height(prawn, child_width(child, width)) })
      end

      def kept_whole?
        @keep_together || @fixed_height
      end

      # A stack at its min_height moves whole, as one given that height; taller, it breaks as any stack.
      def moves_whole?(prawn, width, page_height)
        return true if @min_height && height(prawn, width) <= @min_height

        kept_whole? && !too_high_to_keep?(prawn, width, page_height)
      end

      # From the top of the first child to the bottom of the last, whose aligned height follows the alignment.
      def content_height(prawn, width, valign, room)
        return 0 if @children.empty?

        *others, last = @children
        others.sum { |child| child.height(prawn, child_width(child, width), room) + @gap } +
          last.aligned_height(prawn, child_width(last, width), valign, room)
      end

      # The texts that shrink share what the other children and the gaps leave, counted as content_height counts
      # them. One followed by another child keeps the gap below its last line at its own size, which shrinking
      # only narrows.
      def shrinking_room(prawn, width)
        shrinking = @children.count(&:shrinks?)
        return if shrinking.zero?

        last_index = @children.size - 1
        taken = @children.each_with_index.sum do |child, index|
          child_width = child_width(child, width)
          if child.shrinks? then (index == last_index) ? 0 : child.gap_below(prawn, child_width)
          elsif index == last_index then child.aligned_height(prawn, child_width, :bottom)
          else child.height(prawn, child_width)
          end
        end
        left = inner_height(@fixed_height) - taken - (@gap * last_index)
        raise Prawn::Errors::CannotFit, "#{description} holds #{(-left).round(1)} pt more than its #{@fixed_height} pt let in, before its texts that shrink" unless left.positive?

        left / shrinking.to_f
      end

      def description
        with_role("a stack given a height")
      end

      def child_width(child, width)
        raise ArgumentError, "grow shares the width of a row: it means nothing in a stack" if child.grow

        [child.stacked_width || inner_width(width), inner_width(width)].min
      end
    end

    # The boxes of a document kept with what follows them, waiting for it to be placed together.
    class Group < Stack
      def push(node)
        add(node)
      end

      # Gamba's own grouping of boxes kept with the next: debug: true outlines the boxes, not it.
      def flow_tagged(prawn, cursor, left, width)
        flow_in_structure(prawn, cursor, left, width)
      end
    end

    class Row < Container
      # valign: :stretch draws each container child as high as the row, as CSS's align-items: stretch: a price box
      # beside a label that wraps.
      VALIGNS = (Container::VALIGNS + %i[stretch]).freeze

      def initialize(styles, **options)
        Styles.check_options(options, OPTIONS)
        super
      end

      def paint(prawn, left, top, width, stretched_height = nil)
        box_height = box_height(prawn, width, stretched_height)
        decorate(prawn, left, top, width, box_height || height(prawn, width))
        child_left = left + @padding_left
        paint_children(prawn, child_left, top, width, box_height)
      end

      private

      # Each child is aligned on its own in a row given a height or stretched to a line of a grid.
      def paint_children(prawn, child_left, top, width, box_height)
        room = shrinking_room(prawn, width)
        stretched_height = inner_height(box_height || height(prawn, width)) if @valign == :stretch
        @children.zip(child_widths(width)) do |child, child_width|
          child_top = top - @padding_top
          child_top -= vertical_offset(box_height, child.aligned_height(prawn, child_width, @valign, room)) if aligned?(box_height)
          if stretched_height && child.is_a?(Container)
            child.paint_tagged(prawn, child_left, child_top, child_width, stretched_height)
          else
            child.paint_tagged(prawn, child_left, child_top, child_width, (room if child.shrinks?))
          end
          child_left += child_width + @gap
        end
      end

      def measure(prawn, width)
        widths = child_widths(width)
        if @fixed_height
          room = shrinking_room(prawn, width)
          check_fixed_height(@children.zip(widths).map! { |child, child_width| child.aligned_height(prawn, child_width, :bottom, room) }.max || 0)
          return @fixed_height
        end

        tallest = 0
        @children.each_with_index do |child, index|
          height = child.height(prawn, widths[index])
          tallest = height if height > tallest
        end
        at_least_min_height(@padding_top + @padding_bottom + tallest)
      end

      # Side by side, each text that shrinks has all the row's height.
      def shrinking_room(_prawn, _width)
        inner_height(@fixed_height) if @fixed_height
      end

      def description
        with_role(@fixed_height ? "a row given a height" : "a row")
      end

      # Children told their width take it, a text as wide as its words no more than the others leave it; the others
      # share what is left by their grow, 1 unless told.
      def child_widths(width)
        (@child_widths_by_width ||= {})[width] ||= begin
          room = inner_width(width) - (@gap * [@children.size - 1, 0].max)
          told = @children.sum { |child| child.fit? ? 0 : child.width || 0 }
          widths = @children.map { |child| child.fit? ? [child.width, room - told].min : child.width }
          shared = room - widths.sum { _1 || 0 }
          total_grow = @children.sum { |child| child.width ? 0 : child.grow || 1 }
          raise Prawn::Errors::CannotFit, "a row's children are #{-shared.to_f.round(1)} pt wider than the row: their widths and gaps take #{(inner_width(width) - shared).to_f.round(1)} pt of its #{inner_width(width).to_f.round(1)} pt" if shared.negative?

          widths.each_with_index.map { |child_width, index| child_width || (shared * (@children[index].grow || 1) / total_grow.to_f) }
        end
      end
    end

    # Cells in lines of `columns`: a stack of rows whose cells are all as wide, the last line's included. Pages
    # break between lines, never inside one. gap is one number, or [between lines, between columns].
    class Grid < Stack
      OPTIONS = (Stack::OPTIONS - %i[header] + %i[columns]).freeze

      def initialize(styles, columns:, gap: 0, **options)
        unless columns.is_a?(Integer) && columns.positive?
          raise ArgumentError, "columns is #{columns.inspect}: give the number of cells on a line, 1 or more"
        end

        Styles.check_options(options, OPTIONS)
        line_gap, @column_gap = grid_gaps(gap)
        @columns = columns
        super(styles, gap: line_gap, **options)
      end

      private

      def add(node)
        if node.given_width || node.grow
          raise ArgumentError, "width and grow mean nothing in a grid: its columns share its width equally"
        end
        raise ArgumentError, "#{Text::SHRINKING_NEEDS_A_HEIGHT}, as a cell of the grid" if node.shrinks?

        @children << Line.new(@styles, @columns, @column_gap).tap { _1.parent = self } if @children.empty? || @children.last.full?
        @children.last.push(node)
        self
      end

      def description
        with_role("a grid given a height")
      end

      def grid_gaps(gap)
        case gap
        in Numeric then [gap, gap]
        in [Numeric => line_gap, Numeric => column_gap] then [line_gap, column_gap]
        else raise ArgumentError, "gap is #{gap.inspect}: give one number, or [between lines, between columns]"
        end
      end

      # A line of a grid: a row whose cells take a column each, however many it holds.
      class Line < Row
        def initialize(styles, columns, column_gap)
          super(styles, gap: column_gap)
          @columns = columns
        end

        def push(node)
          node.parent = self
          @children << node
        end

        def full?
          @children.size == @columns
        end

        # Kept with the next line when one of its cells is, a heading in a cell for instance.
        def keep_with_next
          @children.any?(&:keep_with_next)
        end

        private

        # Cells with a background or a border are drawn as high as the line, like those of a CSS grid.
        def paint_children(prawn, child_left, top, width, _box_height)
          line_height = height(prawn, width)
          @children.zip(child_widths(width)) do |child, child_width|
            if child.is_a?(Container)
              child.paint_tagged(prawn, child_left, top, child_width, line_height)
            else
              child.paint_tagged(prawn, child_left, top, child_width)
            end
            child_left += child_width + @gap
          end
        end

        def description
          "a line of a grid"
        end

        def child_widths(width)
          gaps = @gap * (@columns - 1)
          raise Prawn::Errors::CannotFit, "a grid's gaps are #{(gaps - width).to_f.round(1)} pt wider than the grid: they take #{gaps.to_f.round(1)} pt of its #{width.to_f.round(1)} pt" if gaps > width

          Array.new(@children.size, (width - gaps) / @columns.to_f)
        end
      end
    end

    # Children spread in their order over `count` columns as wide as one another, each child whole, the columns as
    # even as can be: the tallest is as short as it gets, as CSS's balanced columns with break-inside: avoid. It
    # moves to the next page whole. gap is one number, or [between children, between columns].
    class Columns < Container
      OPTIONS = (Container::OPTIONS + %i[count]).freeze

      def initialize(styles, count:, gap: 0, **options)
        raise ArgumentError, "count is #{count.inspect}: give the number of columns, 1 or more" unless count.is_a?(Integer) && count.positive?

        Styles.check_options(options, OPTIONS)
        @child_gap, @column_gap = column_gaps(gap)
        @count = count
        super(styles, gap: @child_gap, **options)
      end

      def paint(prawn, left, top, width, stretched_height = nil)
        box_height = box_height(prawn, width, stretched_height)
        decorate(prawn, left, top, width, box_height || height(prawn, width))
        column_width = column_width(width)
        split(prawn, width).each_with_index do |children, index|
          child_left = left + @padding_left + (index * (column_width + @column_gap))
          child_top = top - @padding_top
          child_top -= vertical_offset(box_height, column_height(prawn, width, children)) if aligned?(box_height)
          children.each do |child|
            child.paint_tagged(prawn, child_left, child_top, column_width)
            child_top -= child.height(prawn, column_width) + @gap
          end
        end
      end

      private

      def add(node)
        raise ArgumentError, "width and grow mean nothing in columns: they share its width equally" if node.given_width || node.grow
        raise ArgumentError, "#{Text::SHRINKING_NEEDS_A_HEIGHT}, not in columns" if node.shrinks?

        super
      end

      def measure(prawn, width)
        content_height = split(prawn, width).map { column_height(prawn, width, _1) }.max || 0
        if @fixed_height
          check_fixed_height(content_height)
          return @fixed_height
        end

        at_least_min_height(@padding_top + @padding_bottom + content_height)
      end

      def description
        with_role(@fixed_height ? "columns given a height" : "columns")
      end

      def column_gaps(gap)
        case gap
        in Numeric then [gap, gap]
        in [Numeric => child_gap, Numeric => column_gap] then [child_gap, column_gap]
        else raise ArgumentError, "gap is #{gap.inspect}: give one number, or [between children, between columns]"
        end
      end

      def column_width(width)
        column_width = (inner_width(width) - (@column_gap * (@count - 1))) / @count.to_f
        raise Prawn::Errors::CannotFit, "the gaps of #{description} take #{(@column_gap * (@count - 1)).to_f.round(1)} pt of its #{inner_width(width).to_f.round(1)} pt" unless column_width.positive?

        column_width
      end

      def column_height(prawn, width, children)
        column_width = column_width(width)
        children.sum { _1.height(prawn, column_width) } + (@gap * [children.size - 1, 0].max)
      end

      # The children of each column: of the ways to cut them in order, the one whose tallest column is the shortest,
      # the earliest cuts among equals.
      def split(prawn, width)
        (@split_by_width ||= {})[width] ||= begin
          column_width = column_width(width)
          heights = @children.map { _1.height(prawn, column_width) }
          column_count = [@count, heights.size].min
          sums = heights.each_with_object([0]) { |height, running| running << running.last + height }
          growing = !@gap.negative? && heights.none?(&:negative?)
          cut_children(sums, tallest_columns(sums, column_count, growing), column_count)
        end
      end

      # How high the children from first to last, excluded, are in one column.
      def span(sums, first, last)
        sums[last] - sums[first] + (@gap * (last - first - 1))
      end

      # The tallest column of a cut whose first column holds the children from first to last, excluded.
      def cut_height(sums, rest, first, last)
        [span(sums, first, last), rest[last]].max
      end

      # tallest[columns][first]: the tallest column of the best cut of the children from first on into `columns`.
      # When a column only grows as it takes more children, and the rest only shrinks, the best cut is where they
      # cross.
      def tallest_columns(sums, column_count, growing)
        child_count = sums.size - 1
        # No column holds nothing but the empty rest.
        tallest = [Array.new(child_count + 1) { (_1 == child_count) ? 0 : Float::INFINITY }]
        (1..column_count).each do |columns|
          rest = tallest.last
          tallest << (0..child_count).map do |first|
            lasts = (first + 1..child_count - columns + 1)
            if lasts.none?
              Float::INFINITY
            elsif growing
              crossing = lasts.bsearch { |last| span(sums, first, last) >= rest[last] } || lasts.end
              crossed = cut_height(sums, rest, first, crossing)
              (crossing > first + 1) ? [cut_height(sums, rest, first, crossing - 1), crossed].min : crossed
            else
              lasts.map { |last| cut_height(sums, rest, first, last) }.min
            end
          end
        end
        tallest
      end

      # Column after column, the earliest cut that keeps the best tallest column.
      def cut_children(sums, tallest, column_count)
        first = 0
        column_count.downto(1).map do |columns|
          best = tallest[columns][first]
          last = (first + 1..@children.size - columns + 1).find { cut_height(sums, tallest[columns - 1], first, _1) <= best }
          @children[first...last].tap { first = last }
        end
      end
    end

    # The PDF's outline built from the headings as they are placed: each one under the last heading of a higher
    # level, pointing at the top of its first line.
    class Bookmarks
      def initialize(prawn)
        @prawn = prawn
        # The headings that can still receive subsections, by level: [level, outline item].
        @open = []
      end

      # Prawn's outline adds after its current item: it is pointed at the parent, then back at the end of the root.
      def add(level, title, top)
        return if @paused

        @open.pop while @open.any? && @open.last.first >= level
        outline = @prawn.outline
        root = @prawn.outlines_reference
        parent = @open.empty? ? root : @open.last.last
        begin
          outline.parent = parent
          outline.prev = parent.data.last
          outline.section(title, destination: [@prawn.page.dictionary, :XYZ, nil, top, nil])
        ensure
          outline.parent = root
          outline.prev = root.data.last
        end
        @open << [level, parent.data.last]
      end

      # The headings of what the block draws again, a stack's header on the pages it goes on to, are not added.
      def paused
        paused = @paused
        @paused = true
        yield
      ensure
        @paused = paused
      end
    end

    # Named text attributes, and what they come to for Prawn once a call's own are added.
    class Styles
      TEXT_ATTRIBUTES = %i[font size weight italic color align leading line_height inline_format wrap widows orphans keep_with_next role lang overflow min_size hyphenate trim].freeze
      # The span attribute each style of Prawn's inline format comes to.
      INLINE_STYLES = {bold: {weight: :bold}, italic: {italic: true}, underline: {underline: true}}.freeze
      # What Prawn's inline format gives that no span holds: <strikethrough>, <sub>, <sup>, an anchor, a local link.
      INLINE_UNSUPPORTED = %i[local anchor character_spacing].freeze
      # Attributes of the paragraph's place on the page, not of its glyphs: the layout reads them, Prawn does not.
      LAYOUT_ATTRIBUTES = %i[line_height wrap widows orphans keep_with_next role lang overflow min_size hyphenate trim].freeze
      # What a span of a text can change: its glyphs, not its lines.
      SPAN_ATTRIBUTES = %i[text font size weight italic color link underline].freeze
      # Prawn's styles of a fragment, by the face they draw it in.
      FRAGMENT_STYLES = {normal: [], bold: [:bold], italic: [:italic], bold_italic: %i[bold italic]}.freeze
      FONT_STYLES = %i[normal bold italic bold_italic].freeze
      DEFAULT_STYLE = :default
      NO_ATTRIBUTES = {}.freeze
      ALIGNMENTS = %i[left center right justify].freeze

      def self.check_options(given, accepted)
        known = true
        given.each_key { |key| known &&= accepted.include?(key) }
        return if known

        unknown = given.keys - accepted
        named = unknown.map { "#{_1.inspect}#{Gamba::Suggestion.for(_1, accepted)}" }.join(", ")
        raise ArgumentError, "unknown option#{"s" if unknown.size > 1} #{named}: accepted options are #{accepted.map(&:inspect).join(", ")}"
      end

      # The colours Prawn draws: an RGB hex, [c, m, y, k] or a spot colour; false or nil for none. A CSS hex names the
      # same colour without its #.
      def self.check_color(name, color)
        return if !color || color.is_a?(Gamba::SpotColor) || (color.is_a?(Array) && color.size == 4 && color.all?(Numeric))
        return if color.is_a?(String) && color.match?(/\A\h{6}\z/)

        suggestion = (color.is_a?(String) && color.match?(/\A#\h{6}\z/)) ? " (did you mean #{color.delete_prefix("#").inspect}?)" : ""
        raise ArgumentError, "#{name} is #{color.inspect}#{suggestion}: give an RGB hex such as \"1a2b3c\", [c, m, y, k] or a spot colour"
      end

      def self.check_align(align)
        return if align.nil? || ALIGNMENTS.include?(align)

        raise ArgumentError, "align is #{align.inspect}#{Gamba::Suggestion.for(align, ALIGNMENTS)}: accepted alignments are #{ALIGNMENTS.map(&:inspect).join(", ")}"
      end

      # What a table's columns, header and cells take that a text does too.
      def self.check_cell(options)
        check_align(options[:align])
        check_color(:color, options[:color])
        check_color(:background, options[:background])
      end

      # Prawn's name for a weight and a slant.
      def self.font_style(weight, italic)
        weight ||= :normal
        raise ArgumentError, "weight is #{weight.inspect}#{Gamba::Suggestion.for(weight, %i[normal bold])}: accepted weights are :normal, :bold" unless %i[normal bold].include?(weight)

        FONT_STYLES[((weight == :bold) ? 1 : 0) + (italic ? 2 : 0)]
      end

      attr_reader :prawn, :bookmarks

      # prawn_code: the document is Prawn's, with native blocks in it (Prawn::Document#gamba): what Prawn's code set,
      # its font and size, is where a native table starts from, as it did before the block.
      def initialize(prawn, default_font_features, prawn_code: true)
        @prawn = prawn
        @prawn_code = prawn_code
        @default_font_features = default_font_features
        @attributes_by_name = {}
        @bookmarks = Bookmarks.new(prawn)
      end

      # The same styles for a header or a footer, whose headings are drawn on every page and bookmark none.
      def without_bookmarks
        dup.tap { _1.instance_variable_set(:@bookmarks, nil) }
      end

      def define(name, attributes)
        self.class.check_options(attributes, TEXT_ATTRIBUTES)
        @attributes_by_name[name] = attributes.freeze
      end

      # The default style's font, size, colour and hyphenation, which a table's cells start from.
      def cell_defaults
        defaults = @attributes_by_name.fetch(DEFAULT_STYLE, NO_ATTRIBUTES)
        check_style(DEFAULT_STYLE, defaults)
        defaults.slice(:font, :size, :color, :hyphenate)
      end

      def default_lang
        @attributes_by_name.fetch(DEFAULT_STYLE, NO_ATTRIBUTES)[:lang]
      end

      # Prawn's table places its cells' text by the document's current font size as well as the cell's: in a document
      # of Gamba's own, that is the :default style's, not Prawn's 12 pt that no code of its set. The current font
      # stays, which a Prawn table made beforehand and set in a cell was sized in.
      def with_default_font_size(&)
        size = cell_defaults[:size]
        return yield if @prawn_code || size.nil?

        returned = nil
        # Prawn's font_size returns the size it restores, not what its block returns.
        @prawn.font_size(size) { returned = yield }
        returned
      end

      # The font to set around the text, if any, its fragments and the options of the Prawn call. The content is a
      # string, or an array of spans: strings, or hashes of a text and the attributes it changes.
      def text_arguments(content, style, attributes)
        self.class.check_options(attributes, TEXT_ATTRIBUTES)
        defaults = @attributes_by_name.fetch(DEFAULT_STYLE, NO_ATTRIBUTES)
        check_style(DEFAULT_STYLE, defaults)
        style = nil if style == DEFAULT_STYLE
        styled = named(style)
        check_style(style, styled) if style
        self.class.check_cell(attributes)
        lang_given = attributes.key?(:lang) || styled.key?(:lang)
        own_lang = attributes.fetch(:lang) { styled[:lang] }
        attributes = merged_attributes(defaults, styled, attributes)
        layout = attributes.slice(*LAYOUT_ATTRIBUTES)
        layout[:lang] = own_lang
        layout[:default_lang] = defaults[:lang] unless lang_given
        LAYOUT_ATTRIBUTES.each { attributes.delete(_1) }
        content = inline_spans(content) if attributes.delete(:inline_format)
        font = attributes.delete(:font)
        font_options = single_face?(font) ? {features: @default_font_features} : {}
        color = attributes.delete(:color)
        text_options = text_options(attributes)
        fragments = if content.is_a?(Array)
          span_fragments(content, font, color, text_options.delete(:style))
        else
          check_face(font, text_options[:style])
          [{text: content, color:}.compact]
        end
        {fragments:, font:, font_options:, text_options:, bookmarks: @bookmarks, style:, **layout}
      end

      # A font given by its file, or by the name of one standard face (Courier-Bold), rather than a family.
      def single_face?(font)
        return false if font.nil? || @prawn.font_families.key?(font.to_s)

        (@single_faces ||= {}).fetch(font.to_s) do |name|
          @single_faces[name] = Prawn::Fonts::AFM::BUILT_INS.include?(name) || File.file?(name)
        end
      end

      # A face the font lacks: Prawn raises BadFontFamily or UnknownFont, which say neither what is missing nor how to
      # add it.
      def check_face(font, font_style, alternative = nil, in_table: false)
        return if font.nil? || font_style.nil? || font_style == :normal

        name = font.to_s
        faces = @prawn.font_families[name]
        if faces
          # A family named after a standard font falls back on it, as in Prawn.
          return if faces.key?(font_style) || Prawn::Fonts::AFM::BUILT_INS.include?(name)

          lacking = "#{name.inspect} is registered without #{font_style}"
        elsif !single_face?(font)
          return
        elsif (family, styled = standard_family(name, font_style, in_table))
          raise ArgumentError, "#{name.inspect} is one face of #{family}: name the family, font: #{family.inspect}, " \
            "#{styled}#{alternative}"
        elsif %w[Symbol ZapfDingbats].include?(name)
          raise ArgumentError, "#{name.inspect} is a standard font of one face, without #{font_style}#{alternative}"
        elsif Prawn::Fonts::AFM::BUILT_INS.include?(name)
          lacking = "#{name.inspect} is one face of a standard font, without #{font_style}"
        else
          lacking = "#{name.inspect} is a single face, without #{font_style}"
        end
        raise ArgumentError, "#{lacking}: register its faces, document.register_font \"Name\", normal: \"Name.ttf\", " \
          "#{font_style}: \"Name-#{font_style}.ttf\", then font: \"Name\"#{alternative}"
      end

      # A table cell's spans as Prawn's fragments, in the cell's font and face, coloured as the cell.
      def cell_fragments(spans, font, font_style)
        span_fragments(spans, font, nil, font_style)
      end

      private

      # Courier for Courier-Bold, and the options that reach the face it would take, while the document still has that
      # standard face. Out of a table, that face joins its own style to the one asked; in a table, the header or the
      # styling block asked the rest, so the columns take its own style alone.
      def standard_family(name, font_style, in_table)
        family, faces = Prawn::Document::BUILT_IN_FONT_FAMILIES.find { |_family, standard| standard.value?(name) }
        return unless family

        styles = in_table ? [faces.key(name)] : [faces.key(name), font_style]
        bold, italic = %w[bold italic].map { |part| styles.any? { |style| style.to_s.include?(part) } }
        face = Styles.font_style(bold ? :bold : nil, italic)
        return unless @prawn.font_families.dig(family, face) == faces[face] && @prawn.font_families.dig(family, font_style)

        options = [("weight: :bold" if bold), ("italic: true" if italic)].compact.join(", ")
        [family, in_table ? "with #{options} in its columns" : "with #{options}"]
      end

      # The :default style's, then the named style's, then the call's. The line pitch, leading or line_height, is one:
      # the last of them to tell it wins, its other name dropped.
      def merged_attributes(defaults, styled, given)
        merged = {}.update(defaults, styled, given)
        pitch = [given, styled, defaults].find { _1.key?(:leading) || _1.key?(:line_height) }
        merged.delete(:leading)
        merged.delete(:line_height)
        return merged unless pitch

        merged[:leading] = pitch[:leading] if pitch.key?(:leading)
        merged[:line_height] = pitch[:line_height] if pitch.key?(:line_height)
        merged
      end

      # A value a style holds names the style when it is refused.
      def check_style(name, attributes)
        self.class.check_cell(attributes)
      rescue ArgumentError => exception
        raise ArgumentError, "style #{name.inspect}: #{exception.message}", cause: nil
      end

      def named(name)
        return NO_ATTRIBUTES unless name

        @attributes_by_name.fetch(name) do
          raise ArgumentError, "unknown style #{name.inspect}#{Gamba::Suggestion.for(name, @attributes_by_name.keys)}: " \
            "defined styles are #{@attributes_by_name.keys.map(&:inspect).join(", ")}"
        end
      end

      # Prawn's fragments, each with its weight and slant written out, the text's unless the span gives its own: a
      # fragment without them would take the text's style from the box, and a span could not drop the text's bold.
      # A span given a size keeps it when the text shrinks, as a fragment does in Prawn.
      def span_fragments(spans, font, color, text_font_style)
        raise ArgumentError, "the spans are empty: give at least one, a String or a Hash with text:" if spans.empty?

        text_bold = text_font_style.to_s.include?("bold")
        text_italic = text_font_style.to_s.include?("italic")
        spans.map do |span|
          span = {text: span} if span.is_a?(String)
          unless span.is_a?(Hash) && span[:text].is_a?(String)
            raise ArgumentError, "a span is #{span.inspect}: give a String, or a Hash with text: and the attributes it changes"
          end

          self.class.check_options(span, SPAN_ATTRIBUTES)
          self.class.check_color(:color, span[:color])
          check_link(span)
          font_style = self.class.font_style(span.fetch(:weight) { text_bold ? :bold : :normal }, span.fetch(:italic, text_italic))
          check_face(span[:font] || font, font_style)
          styles = FRAGMENT_STYLES.fetch(font_style)
          styles += [:underline] if span[:underline]
          {text: span[:text], font: span[:font]&.to_s, size: span[:size], color: span[:color] || color, link: span[:link], styles:}.compact
        end
      end

      # The spans of Prawn's inline format: <b> and <strong>, <i> and <em>, <u>, <color rgb>, <font name size>, and
      # <link href> or <a href>. A tag no span can hold raises rather than being drawn as plain text.
      def inline_spans(markup)
        raise ArgumentError, "inline_format: true reads the tags of a String, not of #{markup.class}: give spans as they are" unless markup.is_a?(String)
        return [markup] if markup.empty?

        Prawn::Text::Formatted::Parser.format(markup).map do |fragment|
          unsupported = fragment[:styles] - INLINE_STYLES.keys + INLINE_UNSUPPORTED.select { fragment[_1] }
          unless unsupported.empty?
            raise ArgumentError, "inline_format: true turns <b>, <i>, <u>, <color>, <font> and <link> into spans: #{unsupported.map(&:inspect).join(", ")} has none, in #{fragment[:text].inspect}"
          end

          span = fragment.slice(:text, :font, :size, :color, :link).compact
          fragment[:styles].each { span.merge!(INLINE_STYLES.fetch(_1)) }
          span
        end
      end

      # A link is the URI its words open, as Prawn's <link href>; underline draws the line of Prawn's <u>.
      def check_link(span)
        if span.key?(:link) && !(span[:link].is_a?(String) && !span[:link].empty?)
          raise ArgumentError, "link is #{span[:link].inspect}: give the URI the words open, such as \"https://example.com\""
        end
        return if [nil, true, false].include?(span[:underline])

        raise ArgumentError, "underline is #{span[:underline].inspect}: give true or false"
      end

      def text_options(attributes)
        font_style = self.class.font_style(attributes.delete(:weight), attributes.delete(:italic))
        attributes[:style] = font_style unless font_style == :normal
        attributes.compact
      end
    end
  end
end

# The other boxes, so that Gamba::Layout loaded alone defines them all.
require_relative "table"
require_relative "band"
require_relative "canvas"
