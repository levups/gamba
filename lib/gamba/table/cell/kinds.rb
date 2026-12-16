# frozen_string_literal: true

module Gamba
  module Prawn
    class Table
      class Cell
        class Text < Cell
          # hyphenate is Gamba's, off unless given, as for text: Prawn's cells do not break words.
          TextOptions = %i[inline_format kerning size align valign rotate rotate_around leading single_line skip_encoding overflow min_font_size hyphenate].freeze # rubocop:disable Naming/ConstantName -- Prawn::Table's public name

          TextOptions.each do |option|
            define_method(:"#{option}=") { |value| @text_options[option] = value } unless option == :hyphenate
            define_method(option) { @text_options[option] }
          end

          attr_writer :font, :text_color
          # Set by Gamba's own tables: the spans a cell was given, then the fragments they make in its font and face,
          # drawn as they are, inline_format or not.
          attr_accessor :native_spans
          attr_writer :fragments

          def initialize(pdf, point, options = {})
            @text_options = {}
            super
          end

          def hyphenate=(value)
            @text_options[:hyphenate] = (value == true && @language_of_hyphenate_true) ? @language_of_hyphenate_true.call : value
          end

          # Gamba's own tables: what hyphenate = true stands for, their language rather than the document's, a cell
          # given true by its own hash included.
          def language_of_hyphenate_true=(resolver)
            @language_of_hyphenate_true = resolver
            self.hyphenate = true if @text_options[:hyphenate] == true
          end

          # Gamba's own tables: their language, unless the cell's hash gave a hyphenate of its own.
          def default_hyphenate=(value)
            @text_options[:hyphenate] = value if @text_options[:hyphenate].nil?
          end

          def font
            with_font { @pdf.font }
          end

          def font_style=(style)
            @text_options[:style] = style
          end

          # What the cell was given, before the document's font fills in: Gamba's own tables check the faces with them.
          def font_style
            @text_options[:style]
          end

          def font_name
            @font
          end

          # Gamba's own tables draw a character the cell's font lacks in a fallback font (Gamba::Layout::AutomaticFallback).
          # Not a cell option: Prawn's tables keep Prawn's behaviour.
          def automatic_fallback!
            @automatic_fallback = true
            @natural_content_width = nil
            @min_width = @max_width = nil unless @width
          end

          def natural_content_width
            @natural_content_width ||= [@automatic_fallback ? fallback_content_width : styled_width_of(@content), @pdf.bounds.width].min
          end

          def natural_content_height
            with_font do
              @laid_out_box = text_box(width: spanned_content_width + FPTolerance)
              @laid_out_box.render(dry_run: true, keep_layout: true)
              @layout_inputs = layout_inputs
              @laid_out_box.height + @laid_out_box.line_gap
            end
          end

          def draw_content
            with_font do
              @pdf.move_down((@pdf.font.line_gap + @pdf.font.descender) / 2)
              with_text_color do
                if laid_out_box_reusable?
                  @laid_out_box.render_laid_out([0, @pdf.cursor])
                else
                  text_box(width: spanned_content_width + FPTolerance, height: spanned_content_height + FPTolerance, at: [0, @pdf.cursor]).render
                end
              end
            end
          end

          def set_width_constraints
            unless @min_width
              @min_width = padding_left + padding_right + [natural_content_width, styled_width_of("M")].min
              super
            end
          end

          protected

          def with_font
            @pdf.save_font do
              document_style = @pdf.font.options[:style]
              style = drawn_style || (document_style if document_style && !in_its_regular?)
              @pdf.font(@font || @pdf.font.family, style ? {style:} : Document::DEFAULT_FONT_OPTIONS)
              yield
            end
          end

          def with_text_color
            return yield unless @text_color

            begin
              old_color = @pdf.fill_color || "000000"
              @pdf.fill_color(@text_color)
              yield
            ensure
              @pdf.fill_color(old_color)
            end
          end

          def text_box(extra_options = {})
            inline_format = @text_options[:inline_format]
            if @fragments
              options = drawn_text_options.except(:inline_format).merge(extra_options).merge(document: @pdf)
              new_text_box(Prawn::Text::Formatted::Box, @fragments.map(&:dup), options)
            elsif inline_format
              options = drawn_text_options.except(:inline_format).merge(extra_options).merge(document: @pdf)
              array = @pdf.text_formatter.format(@content, *(inline_format.is_a?(Array) ? inline_format : []))
              new_text_box(Prawn::Text::Formatted::Box, array, options)
            else
              new_text_box(Prawn::Text::Box, @content, drawn_text_options.merge(extra_options).merge(document: @pdf))
            end
          end

          def styled_width_of(text)
            return fragments_width if @fragments && text.equal?(@content)
            return @pdf.width_of(text, @text_options) unless @sized_in_its_font

            with_font { @pdf.width_of(text, drawn_text_options) }
          end

          # As wide as Prawn measures the same words in markup (Prawn::Document#width_of with inline_format).
          def fragments_width
            with_font do
              arranger = Prawn::Text::Formatted::Arranger.new(@pdf, drawn_text_options.except(:inline_format))
              arranger.consumed = @fragments.map(&:dup)
              arranger.finalize_line
              arranger.line_width
            end
          end

          def fallback_content_width
            fallback = Gamba::Layout::AutomaticFallback
            text = fallback.utf8_or_nil(@content)
            # Inline formatting names fonts and faces of its own: each run is measured in its own.
            return styled_width_of(@content) if @fragments || text.nil? || (!@text_options[:inline_format] && with_font { fallback.covers?(@pdf.font, text) })

            with_font { fallback.width_of(@pdf, @content, drawn_text_options) }
          end

          private

          def new_text_box(box_class, text, options)
            @automatic_fallback ? Gamba::Layout::AutomaticFallback.box(box_class, text, options) : box_class.new(text, options)
          end

          # A font of one face, given by its file or by a standard face's name, its own or the document's, is its own
          # regular: asked by name, Prawn would look it up in a family it does not have.
          def drawn_style
            style = @text_options[:style]
            (style == :normal && @sized_in_its_font && one_face?) ? nil : style
          end

          def one_face?
            @font ? !@pdf.font_families.key?(@font.to_s) : @pdf.font.family.nil?
          end

          def drawn_text_options
            (drawn_style == @text_options[:style]) ? @text_options : @text_options.except(:style)
          end

          # A cell of Gamba's own tables in a font of its own is in its regular unless it names a style, as a text is:
          # the style of the document around is not its own. A family without a regular takes it still, as in Prawn.
          def in_its_regular?
            return false unless @sized_in_its_font && @font

            faces = @pdf.font_families[@font.to_s]
            faces.nil? || faces.key?(:normal)
          end

          # A cell is laid out while the table is sized, then drawn: the layout is drawn again unless
          # before_rendering_page, the document or a truncating height changed what the cell would wrap.
          def laid_out_box_reusable?
            @laid_out_box&.layout_reusable? && @laid_out_box.height <= spanned_content_height + FPTolerance &&
              same_layout_inputs?
          end

          def layout_inputs
            [@content.dup, spanned_content_width, @text_options.dup, @pdf.font, @pdf.font_size, @pdf.default_leading,
              @pdf.character_spacing, @pdf.text_direction, @pdf.fallback_fonts, @pdf.default_kerning?]
          end

          def same_layout_inputs?
            content, width, text_options, font, font_size, leading, character_spacing, direction, fallback_fonts, kerning = @layout_inputs
            content == @content && width == spanned_content_width && text_options == @text_options && font == @pdf.font &&
              font_size == @pdf.font_size && leading == @pdf.default_leading && character_spacing == @pdf.character_spacing &&
              direction == @pdf.text_direction && fallback_fonts == @pdf.fallback_fonts && kerning == @pdf.default_kerning?
          end
        end

        class Subtable < Cell
          attr_reader :subtable

          def initialize(pdf, point, options = {})
            super
            @subtable = options[:content]
            @padding = [0, 0, 0, 0]
          end

          def text_color=(color)
            @subtable.cells.text_color = color
          end

          def natural_content_width
            @subtable.cells.width
          end

          def min_width
            @subtable.cells.min_width
          end

          def max_width
            @subtable.cells.max_width
          end

          def natural_content_height
            @subtable.cells.height
          end

          def draw_content
            @subtable.draw
          end
        end

        class Image < Cell
          def initialize(pdf, point, options = {})
            @image_options = {}
            super
            @pdf_object, @image_info = @pdf.build_image_object(@file)
            @natural_width, @natural_height = @image_info.calc_image_dimensions(@image_options)
          end

          def image=(file)
            @file = file
          end

          {scale: :scale, fit: :fit, image_height: :height, image_width: :width, position: :position, vposition: :vposition}.each do |setter, option|
            define_method(:"#{setter}=") { |value| @image_options[option] = value }
          end

          def natural_content_width
            @natural_width
          end

          def natural_content_height
            @natural_height
          end

          def draw_content
            @pdf.embed_image(@pdf_object, @image_info, @image_options)
          end
        end

        # Stands in the place a spanning cell covers beyond its first row and column, passing on the styles of
        # its right and bottom edges.
        class SpanDummy < Cell
          def initialize(pdf, master_cell)
            super(pdf, [0, pdf.cursor])
            @master_cell = master_cell
            @padding = [0, 0, 0, 0]
          end

          def natural_content_height
            0
          end

          def natural_content_width
            0
          end

          def avg_spanned_min_width
            @master_cell.avg_spanned_min_width
          end

          def draw_borders(_point)
          end

          def draw_bounded_content(_point)
          end

          # The spanning cell is the table cell element; its stand-ins make none.
          def tag_content
            yield
          end

          def padding_right=(value)
            @master_cell.padding_right = value if rightmost?
          end

          def padding_bottom=(value)
            @master_cell.padding_bottom = value if bottommost?
          end

          def border_right_color=(value)
            @master_cell.border_right_color = value if rightmost?
          end

          def border_bottom_color=(value)
            @master_cell.border_bottom_color = value if bottommost?
          end

          def border_right_width=(value)
            @master_cell.border_right_width = value if rightmost?
          end

          def border_bottom_width=(value)
            @master_cell.border_bottom_width = value if bottommost?
          end

          def background_color
            @master_cell.background_color
          end

          private

          def rightmost?
            @column == @master_cell.column + @master_cell.colspan - 1
          end

          def bottommost?
            @row == @master_cell.row + @master_cell.rowspan - 1
          end
        end
      end
    end
  end
end
