# frozen_string_literal: true

module Gamba
  module Layout
    # A table of named columns as a box: as wide as its box, broken across pages with its header when a stack
    # flows it. Prawn's table lays it out and draws it.
    class Table < Node
      OPTIONS = (Node::OPTIONS + %i[columns header stripes cell]).freeze
      COLUMN_OPTIONS = %i[title width min_width align weight italic size color header].freeze
      HEADER_OPTIONS = %i[align weight italic size color background].freeze
      CELL_OPTIONS = %i[padding size font color background borders border_width border_color hyphenate].freeze
      DEFAULT_HEADER = {weight: :bold}.freeze
      ROLES = %i[table artifact].freeze
      DEFAULT_ROLE = :table
      KIND = "a table"
      # A native name on the left, the name of Prawn's cell on the right.
      PRAWN_CELL_NAMES = {color: :text_color, background: :background_color}.freeze
      # Prawn starts a new page unless a row is strictly shorter than what is left of the page: a table that
      # fills the page to the point would be cut. Measured a hair higher, it fits with room to spare or moves.
      PAGE_BREAK_SLACK_POINTS = 0.001
      WIDEST_COLUMNS_NAMED = 3

      def initialize(rows, styling, styles, **options)
        Styles.check_options(options, OPTIONS)
        super(**options.slice(*Node::OPTIONS))
        @rows = rows
        @styling = styling
        @styles = styles
        @columns = checked_columns(options[:columns] || inferred_columns)
        @header = checked_header(options.fetch(:header, true))
        @stripes = checked_stripes(options[:stripes])
        @cell = options.fetch(:cell, {})
        Styles.check_options(@cell, CELL_OPTIONS)
        check_hyphenate(@cell.fetch(:hyphenate) { styles.cell_defaults[:hyphenate] })
        Styles.check_cell(@cell)
        check_border_color(@cell[:border_color])
      end

      # Its own lang:, or else the :default style's unless a container gives one: its tag and its cells' hyphenation
      # agree.
      def lang
        super || (@styles.default_lang unless @parent&.enclosing_lang)
      end

      def paint(prawn, left, top, width)
        return if data.empty?

        table = table(prawn, width)
        prawn.y = top
        within(prawn, left, width) { @styles.with_default_font_size { table.draw } }
      end

      # Prawn draws a row higher than a page past its bottom: here it raises, as any box that cannot be split does.
      def flow(prawn, cursor, left, width)
        check_rows_fit(prawn, cursor, width) unless data.empty?
        paint(prawn, left, cursor.y, width)
        cursor.y = prawn.y unless data.empty?
      end

      # A page can start with the header and the first row.
      def first_height(prawn, width, _page_height)
        return 0 if data.empty?

        table(prawn, width).rows(0..[@header ? 1 : 0, data.size - 1].min).height + PAGE_BREAK_SLACK_POINTS
      end

      private

      # The table element holds the elements its cells make as they are drawn (Prawn::Table::Cell#tag_content).
      def tag_body(_prawn)
        yield
      end

      def measure(prawn, width)
        data.empty? ? 0 : table(prawn, width).height + PAGE_BREAK_SLACK_POINTS
      end

      def description
        with_role("a table")
      end

      def check_rows_fit(prawn, cursor, width)
        heights = table(prawn, width).row_heights
        header = @header ? heights.first : 0
        body = @header ? heights.drop(1) : heights
        tallest = body.max || 0
        return if header + tallest <= cursor.page_height + FIT_TOLERANCE_POINTS

        what = if body.empty? then "its header is #{header.to_f.round(1)} pt high"
        else "its row #{body.index(tallest) + 1} is #{tallest.to_f.round(1)} pt high#{" under a #{header.to_f.round(1)} pt header" if @header}"
        end
        raise Prawn::Errors::CannotFit, "#{description}: #{what}, the page has #{cursor.page_height.to_f.round(1)} pt"
      end

      # Without columns, a table of hashes has those of its first row.
      def inferred_columns
        first = @rows.first
        unless first.is_a?(Hash)
          raise ArgumentError, 'columns are missing: name them, columns: {total: {title: "Total", align: :right}}, or give rows as hashes'
        end

        first.keys.to_h { |name| [name, {}] }
      end

      def checked_columns(columns)
        columns.each do |name, options|
          Styles.check_options(options, COLUMN_OPTIONS)
          Styles.check_cell(options)
          check_column_width(name, options)
          header = options[:header]
          raise ArgumentError, "column #{name.inspect}: header is #{header.inspect}: give true for a column that heads its rows" unless header.nil? || header == true || header == false
        end
        raise ArgumentError, "a table needs at least one column" if columns.empty?

        columns
      end

      def check_column_width(name, options)
        width = options[:width]
        min_width = options[:min_width]
        told = width.is_a?(Numeric) && width.positive?
        raise ArgumentError, "column #{name.inspect}: width is #{width.inspect}: give a width in points, or :fit for its widest cell" unless told || [nil, :fit].include?(width)
        return if min_width.nil?
        raise ArgumentError, "column #{name.inspect}: min_width is #{min_width.inspect}: give a width in points, above 0" unless min_width.is_a?(Numeric) && min_width.positive?
        raise ArgumentError, "column #{name.inspect}: min_width bounds a column of width: :fit, its widest cell" unless width == :fit
      end

      # The rows' backgrounds in turn.
      def checked_stripes(stripes)
        return stripes unless stripes
        raise ArgumentError, "stripes is #{stripes.inspect}: give the rows' backgrounds in turn, [\"ffffff\", \"eeeeee\"]" unless stripes.is_a?(Array) && stripes.any?

        stripes.each { |color| Styles.check_color(:stripes, color) }
        stripes
      end

      # One colour for every side, or one per side as prawn-table takes them: [vertical, horizontal], [top, horizontal,
      # bottom] or [top, right, bottom, left].
      def check_border_color(color)
        return Styles.check_color(:border_color, color) unless color.is_a?(Array) && (2..4).cover?(color.size)

        color.each { |side| Styles.check_color(:border_color, side) }
      end

      def checked_header(header)
        return header ? DEFAULT_HEADER : nil unless header.is_a?(Hash)

        Styles.check_options(header, HEADER_OPTIONS)
        Styles.check_cell(header)
        {**DEFAULT_HEADER, **header}
      end

      def data
        @data ||= begin
          body = @rows.map { |row| @columns.each_key.map { |name| value(row, name) } }
          @header ? [@columns.map { |name, options| options.fetch(:title) { name.to_s.tr("_", " ").capitalize } }, *body] : body
        end
      end

      def value(row, name)
        case row
        when Hash then row[name]
        when Array then raise ArgumentError, "a row is an array: rows are hashes, or objects answering the columns' names (Prawn's table of arrays is document.prawn.table)"
        else row.public_send(name)
        end
      end

      # Columns given all their widths keep them; otherwise the table takes the width of its box.
      def table(prawn, width)
        return @table if @table_width == width

        @block_widths = {}
        @table = made_table(prawn, width, column_widths(prawn, width))
        @table_width = width
        @table
      rescue Prawn::Errors::CannotFit, Prawn::Errors::IncompatibleStringEncoding => exception
        message = if exception.message == exception.class.name then " has a glyph wider than its cell"
        elsif exception.is_a?(Prawn::Errors::CannotFit) && (narrow = too_narrow(width)) then narrow
        else ": #{exception.message}"
        end
        raise exception.class, "#{description}#{message}", exception.backtrace, cause: nil
      end

      # Prawn's table refuses a width below the sum of its columns' minimums: what that sum is, the widest columns
      # and what would narrow them. nil unless that is what failed, at the box's width: @made is set once the table's
      # block has run, which may give the table a width of its own.
      def too_narrow(width)
        return unless @made && (@made.width - width).abs < Prawn::FLOAT_PRECISION && @made.cells.min_width - width > Prawn::FLOAT_PRECISION

        count = @made.column_length
        min_width_by_column = Prawn::Table::ColumnWidthCalculator.new(@made.cells).cell_values_by_index(:column, :avg_spanned_min_width, :max)
        columns = (0...count).map { |index| narrowing(index, count, min_width_by_column.fetch(index, 0)) }
        needed = columns.sum { |_, _, minimum| minimum }
        widest = columns.min_by(WIDEST_COLUMNS_NAMED) { |_, _, minimum, index| [-minimum, index] }
        takes = widest.map { |name, kind, minimum| "#{name} #{column_need(kind, minimum)}" }
        more = count > widest.size
        fixes = widest.group_by { |_, kind| (kind == :fixed) ? :told : kind }.map do |kind, named|
          [column_fix(kind, named.map(&:first), more), named.sum { |_, _, minimum| minimum }]
        end
        enough = fixes.filter_map { |fix, points| fix if points >= needed - width }
        needed_text, width_text = distinct_points(needed, width)
        " needs #{needed_text} pt#{" for its #{count} columns" if more}, its box has #{width_text} pt: " \
          "#{takes.join(", ")}; #{enough.any? ? enough.join(", or ") : fixes.map(&:first).join(", and ")}"
      end

      # A column's name, why it is as wide as it is, and that width: held at its min_width, given a width by the table's
      # block, fitted to its widest cell, told a width, or its cells' own minimum, as Prawn measured it across the
      # table. The :fit probe leaves min_width out, unless the block holds the column; the table it sizes already
      # counts it. A span in the rows shifts the columns: those are named by position, and keep the options of the
      # column at that position, as Prawn does.
      def narrowing(index, count, measured)
        column = @made.column(index)
        name = (count == @columns.size) ? @columns.keys[index] : "column #{index + 1}"
        options = @columns.values[index]
        fit = options && options[:width] == :fit
        held_by_block = (block_width = @block_widths[index]) && (block_width - column.map(&:min_width_ignoring_span).max).abs < Prawn::FLOAT_PRECISION
        min_width = options[:min_width] if fit && !held_by_block
        minimum = @probing ? [measured, min_width || 0].max : measured
        at_minimum = ->(points) { points.is_a?(Numeric) && (points - minimum).abs < Prawn::FLOAT_PRECISION }
        kind = if at_minimum.call(min_width) then :min_width
        elsif column.none? { |cell| at_minimum.call(cell.min_width) && at_minimum.call(cell.max_width) } then :content
        elsif at_minimum.call(@block_widths[index]) then :block
        elsif fit then :fit
        elsif options && at_minimum.call(options[:width]) then :told
        else :fixed
        end
        [name.is_a?(Symbol) ? name.inspect : name, kind, minimum, index]
      end

      # Runs the table's block, and notes the widest width it gives cells of each column, in the probe or the table it
      # sizes: the block holds a column only at that width.
      def styled_widths(table)
        cell_widths = -> { (0...table.column_length).map { |index| table.column(index).map { _1.instance_variable_get(:@width) } } }
        before = cell_widths.call
        yield
        after = cell_widths.call
        before.each_with_index do |column_before, index|
          set = column_before.zip(after[index]).filter_map { |old, new| new if new != old }.max
          @block_widths[index] = [@block_widths[index], set].compact.max if set
        end
      end

      def column_need(kind, minimum)
        points = minimum.to_f.round(1)
        case kind
        when :told then "is told #{points} pt"
        when :min_width then "is held at #{points} pt by its min_width"
        when :block then "is set to #{points} pt in the table's block"
        when :fit then "is fitted to #{points} pt by width: :fit"
        when :fixed then "is #{points} pt wide"
        else "takes #{points} pt at least"
        end
      end

      def column_fix(kind, names, more)
        listed = sentence(names)
        case kind
        when :told, :fixed then "give #{listed} #{(names.size > 1) ? "narrower widths" : "a narrower width"}"
        when :min_width then "lower the min_width of #{listed}"
        when :block then "narrow #{listed} in the table's block"
        when :fit then "give #{listed} #{(names.size > 1) ? "widths" : "a width"} in points instead of :fit"
        else "give the cells a smaller size or less padding#{", or the table fewer columns" if more}"
        end
      end

      # "a, b and c".
      def sentence(words)
        (words.size > 1) ? "#{words[0..-2].join(", ")} and #{words.last}" : words.first.to_s
      end

      # The width needed and the box's, rounded apart: never "needs 540.0 pt, its box has 540.0 pt". Prawn refuses a
      # table only past FLOAT_PRECISION, which ten digits tell apart.
      def distinct_points(needed, width)
        digits = (1..10).find { |places| needed.round(places) > width.round(places) } || 10
        [needed.to_f.round(digits), width.to_f.round(digits)]
      end

      # Unless filling its width, the table keeps its columns at their natural widths.
      def made_table(prawn, width, column_widths, filling: true)
        options = prawn_options(prawn, width, column_widths)
        options.delete(:width) unless filling
        within(prawn, prawn.bounds.absolute_left, width) do
          @styles.with_default_font_size do
            @made = nil
            @probing = !filling
            prawn.make_table(data, options) do |table|
              table.cells.each { |cell| cell.automatic_fallback! if cell.is_a?(Prawn::Table::Cell::Text) }
              style_columns(table)
              mark_row_headers(table)
              style(table.row(0), @header) if @header
              styled_widths(table) { @styling.call(table) } if @styling
              check_faces(table)
              @made = table
            end
          end
        end
      end

      # Each column's width: told, or with width: :fit its widest cell, header included, as styled and padded, and
      # no less than its min_width; nil to share what the others leave.
      def column_widths(prawn, width)
        widths = @columns.each_value.map { |options| options[:width] }
        return widths unless widths.include?(:fit)

        probe = made_table(prawn, width, widths.map { (_1 == :fit) ? nil : _1 }, filling: false)
        @columns.each_value.with_index.map do |options, index|
          next options[:width] unless options[:width] == :fit

          [probe.column(index).width, options[:min_width] || 0].max
        end
      end

      # Once the styling block has had its say: a face a cell asks for and its font lacks says so.
      def check_faces(table)
        hint = header_hint
        table.cells.each do |cell|
          next unless cell.is_a?(Prawn::Table::Cell::Text) && (font = cell.font_name) && (font_style = cell.font_style)

          @styles.check_face(font, font_style, (hint.last if hint && cell.row.zero? && font_style == hint.first), in_table: true)
        end
      end

      # The table's lang:, or else its nearest container's, the :default style's or the document's.
      def cells_language(prawn, hyphenate)
        hyphenation_language(prawn, hyphenate, default_lang: @styles.default_lang)
      end

      # The header's own face, and how to drop it: a cell of the first row in that face may take a regular header.
      def header_hint
        return unless @header && (style = Styles.font_style(@header[:weight], @header[:italic])) != :normal

        drops = [("weight: :normal" if @header[:weight] == :bold), ("italic: false" if @header[:italic])].compact
        [style, "; or header: {#{drops.join(", ")}}"]
      end

      # Prawn's table measures a cell's text in the document's font and draws it in the cell's: each native cell is
      # measured in its own (Prawn::Table::Cell#sized_in_its_font=), so it fits what it draws. Its words break as a
      # text's do.
      def prawn_options(prawn, width, widths)
        cell = {**@styles.cell_defaults, **@cell}
        language = cells_language(prawn, cell.delete(:hyphenate))
        cell_style = {sized_in_its_font: true, **prawn_cell_style(cell)}
        # A cell the styling block gives hyphenate = true takes the table's language, as the table's own cells do.
        cell_style[:language_of_hyphenate_true] = -> { cells_language(prawn, true) || false }
        cell_style[:default_hyphenate] = language if language
        options = {header: !@header.nil?, cell_style:}
        options[:row_colors] = @stripes if @stripes
        options[:column_widths] = widths.each_with_index.to_h { |column_width, index| [index, column_width] }.compact
        options[:width] = width unless widths.all?
        options
      end

      def style_columns(table)
        @columns.each_value.with_index { |options, index| style(table.column(index), options.except(:title, :width, :min_width, :header)) }
      end

      # A tagged document reads the cells of a header: true column as their rows' headers; its title stays the
      # header of its column (Prawn::Table#mark_header_cells).
      def mark_row_headers(table)
        @columns.each_value.with_index do |options, index|
          table.column(index).each { |cell| cell.tag_role = :row_header } if options[:header]
        end
      end

      def style(cells, options)
        style = prawn_cell_style(options.except(:weight, :italic))
        style[:font_style] = Styles.font_style(options[:weight], options[:italic]) if options[:weight] || options[:italic]
        cells.style(style)
      end

      def prawn_cell_style(options)
        options.transform_keys { |name| PRAWN_CELL_NAMES.fetch(name, name) }
      end

      # Prawn's table reads its left edge and the width it may take from the bounds.
      def within(prawn, left, width, &)
        bounds = prawn.bounds
        prawn.indent(left - bounds.absolute_left, bounds.absolute_right - left - width, &)
      end
    end
  end
end
