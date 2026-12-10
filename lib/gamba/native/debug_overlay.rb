# frozen_string_literal: true

module Gamba
  module Layout
    # What Gamba.document(debug: true) draws over each page when the document is rendered, to see why a layout came
    # out as it did: the margins, the outline of every box, a box split across pages outlined on each, and the
    # baseline of every line of text. Boxes report themselves as they are placed; nothing is drawn until render,
    # so the overlay moves nothing, and without it the document is the same to the byte.
    class DebugOverlay
      MARGIN_COLOR = "999999"
      BOX_COLOR = "e5007d"
      BASELINE_COLOR = "00a0e6"
      LINE_WIDTH = 0.5
      BASELINE_WIDTH = 0.25
      MARGIN_DASH = 2

      # The part of a flowing box on the page it is on: top is nil until the box goes on, on the next page. offset
      # is where the box started in the page's content, nil once it went on to another page.
      Part = Struct.new(:page, :top, :left, :width, :bounds, :within_margins, :offset)

      # debug: as Gamba.document and Prawn::Document#gamba take it: once on, the document keeps its overlay.
      def self.attach(prawn, debug)
        unless [nil, true, false].include?(debug)
          raise ArgumentError, "debug is #{debug.inspect}: give true to draw the margins, the boxes and the baselines over each page"
        end

        prawn.debug_overlay ||= new(prawn) if debug
      end

      def initialize(prawn)
        @prawn = prawn
        # By page, not number: Prawn code may insert or delete pages before the document is rendered.
        @outlines = Hash.new { |outlines, page| outlines[page] = [] }.compare_by_identity
        @baselines = Hash.new { |baselines, page| baselines[page] = [] }.compare_by_identity
        @parts = []
        @drawn_by_page = {}.compare_by_identity
      end

      # A box flowing from the cursor: outlined on each page it is on, from where it starts, or the top of its room,
      # down to the bottom of its room, or where it ends. A box that moves to the next page before drawing anything
      # is outlined there only.
      def flow(cursor, left, width)
        bounds = @prawn.bounds
        part = Part.new(@prawn.page, cursor.y, left, width, bounds, bounds.equal?(@prawn.margin_box), content_size)
        @parts.push(part)
        result = yield
        resume(part)
        # The space Prawn leaves below a last line may run past the room's bottom, which is where the box ends.
        outline(part.left, part.top, part.width, part.top - [cursor.y, bottom_of(part)].max)
        result
      ensure
        # By identity: a part starting where its container's does equals it.
        @parts.delete_if { _1.equal?(part) }
      end

      # A box placed whole, at a place its container chose. A gap can leave the cursor below the room before the next
      # box moves to the next page: nothing of the box is on this one.
      def outline(left, top, width, height)
        return if height.negative? || @prawn.page.in_stamp_stream?

        @outlines[@prawn.page] << [left, top, width, height]
      end

      # A fragment of text drawn from x to the right, its baseline at y, relative to the bounds it is drawn in. A
      # stamp is drawn on pages unknown here.
      def baseline(x, width, y)
        return if @prawn.page.in_stamp_stream?

        bounds = @prawn.bounds
        @baselines[@prawn.page] << [bounds.absolute_left + x, bounds.absolute_bottom + y, width]
      end

      # A stack's decoration, drawn beneath what the page holds of it once that is known, is not what the boxes
      # flowing in it drew.
      def inserted(offset, bytesize)
        @parts.each { |part| part.offset += bytesize if part.page.equal?(@prawn.page) && part.offset&.>=(offset) }
      end

      # Called by the document before it leaves the current page: each box flowing on it ends there, at the bottom
      # of its room.
      def leaving_page
        @parts.each do |part|
          resume(part)
          next unless part.page.equal?(@prawn.page)

          bottom = bottom_of(part)
          outline(part.left, part.top, part.width, part.top - bottom) unless empty?(part) || part.top <= bottom
          part.top = nil
        end
      end

      # Drawn over what each page holds, as artifacts in a tagged document. Rendered again, the document gets only
      # what was added since: a dynamic band outlines itself again, at the same place.
      def draw
        (1..@prawn.page_count).each do |page_number|
          @prawn.go_to_page(page_number)
          page = @prawn.page
          drawn_outlines, drawn_baselines = @drawn_by_page[page]
          outlines = @outlines[page] - drawn_outlines.to_a
          baselines = @baselines[page] - drawn_baselines.to_a
          next if drawn_outlines && outlines.empty? && baselines.empty?

          @prawn.close_graphics_states
          @prawn.tag_artifact { @prawn.canvas { draw_page(outlines, baselines, margins: drawn_outlines.nil?) } }
          @drawn_by_page[page] = [@outlines[page].dup, @baselines[page].dup]
        end
      end

      private

      # A part goes on, on the page the box is now on, at the top of its room there.
      def resume(part)
        return if part.top

        part.page = @prawn.page
        part.top = room(part).absolute_top
        part.offset = nil
      end

      # Nothing drawn since the part started, even if the cursor moved: the box went to the next page whole.
      def empty?(part)
        content_size == part.offset
      end

      # The margin box is made anew on each page: a box flowing in it flows in the current one.
      def room(part)
        part.within_margins ? @prawn.margin_box : part.bounds
      end

      def bottom_of(part)
        bounds = room(part)
        bounds.stretchy? ? @prawn.margin_box.absolute_bottom : bounds.absolute_bottom
      end

      def content_size
        @prawn.page.content_stream.bytesize
      end

      def draw_page(outlines, baselines, margins:)
        @prawn.save_graphics_state do
          @prawn.line_width = LINE_WIDTH
          draw_margins if margins
          @prawn.stroke_color = BOX_COLOR
          outlines.each { |left, top, width, height| @prawn.stroke_rectangle([left, top], width, height) }
          @prawn.line_width = BASELINE_WIDTH
          @prawn.stroke_color = BASELINE_COLOR
          baselines.each { |x, y, width| @prawn.stroke_horizontal_line(x, x + width, at: y) }
        end
      end

      def draw_margins
        body = @prawn.margin_box
        @prawn.stroke_color = MARGIN_COLOR
        @prawn.dash(MARGIN_DASH)
        @prawn.stroke_rectangle([body.absolute_left, body.absolute_top], body.width, body.height)
        @prawn.undash
      end
    end
  end
end
