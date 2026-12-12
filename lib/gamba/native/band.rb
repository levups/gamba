# frozen_string_literal: true

module Gamba
  module Layout
    # What a header or a footer block knows of the page it is drawn on.
    Page = Data.define(:number, :total)
    # A page of a document written as it is built (Gamba.document(to:)) before the last one is known: reading its
    # total stops the band, which is drawn again once the document closes, in a form XObject the page already shows.
    WrittenPage = Data.define(:number) do
      def total
        throw WrittenPage, WrittenPage
      end

      def to_h(&)
        total
      end

      def deconstruct
        total
      end

      def deconstruct_keys(keys)
        (keys.nil? || keys.include?(:total)) ? total : {number:}
      end
    end

    # A header or a footer: a stack built again for each page once the document knows how many it has, drawn in
    # room taken from the page's margin box so the body never runs under it.
    class Band
      EDGES = {header: :top, footer: :bottom}.freeze

      def initialize(prawn, styles, name, gap, block)
        @prawn = prawn
        @styles = styles
        @name = name
        @gap = gap
        @block = block
      end

      # The room is the height the band has on the page it is declared on, with the pages known then; it is kept on
      # the pages that follow.
      def reserve
        first_page = @prawn.page_number
        @height = stack(Page.new(number: first_page, total: @prawn.page_count)).height(@prawn, @prawn.margin_box.width)
        @prawn.page.margins[EDGES.fetch(@name)] += @height + @gap
        @prawn.__send__(:generate_margin_box)
        @prawn.y = [@prawn.y, @prawn.margin_box.absolute_top].min
        @prawn.repeat(->(page_number) { page_number >= first_page }, dynamic: true) { paint }
      end

      private

      def stack(page)
        stack = Stack.new(@styles)
        @block.call(stack, page)
        stack
      end

      # A page written before the total is known, whose band reads it, shows a form XObject drawn at the end.
      def paint
        number = @prawn.page_number
        total = @prawn.streaming? ? @prawn.__send__(:known_page_total) : @prawn.page_count
        stack = catch(WrittenPage) { stack(total ? Page.new(number:, total:) : WrittenPage.new(number:)) }
        # The repeater draws each page from the same graphic state.
        return @prawn.__send__(:draw_when_total_known, self, @total_state ||= @prawn.graphic_state.dup) { paint } if stack.equal?(WrittenPage)

        draw(stack, number)
      end

      # On the whole page as bounds: a table of the band then finds room where the margin box has none.
      def draw(stack, number)
        body = @prawn.margin_box
        height = stack.height(@prawn, body.width)
        if height > @height + FIT_TOLERANCE_POINTS
          raise Prawn::Errors::CannotFit, "the #{@name} is #{height.round(1)} pt high on page #{number}, " \
            "#{@height.round(1)} pt were kept for it, its height on the page it was declared on"
        end

        top = (@name == :header) ? body.absolute_top + @gap + @height : body.absolute_bottom - @gap
        @prawn.debug_overlay&.outline(body.absolute_left, top, body.width, height)
        @prawn.tag_artifact(:Pagination, @name.capitalize) do
          @prawn.canvas { stack.paint(@prawn, body.absolute_left, top, body.width) }
        end
      end
    end
  end
end
