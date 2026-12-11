# frozen_string_literal: true

module Gamba
  # Sets the values of an existing PDF's form fields, with appearances Gamba draws as it does for the fields it writes,
  # or with flatten: true, draws them into their pages and leaves no form. The source's JavaScript actions are dropped.
  class Fill < Combine
    WIDGET = PDF::Core::Name.new(value: "Widget")
    TEXT = PDF::Core::Name.new(value: "Tx")
    BUTTON = PDF::Core::Name.new(value: "Btn")
    CHOICE = PDF::Core::Name.new(value: "Ch")
    OFF = :Off
    # Annotation flag Hidden (ISO 32000-1 table 165).
    HIDDEN = 2
    # Fields within fields, at most: real forms nest a handful, crafted ones loop.
    MAX_FIELD_DEPTH = 32
    DEFAULT_SIZE = 10
    # A field's value, default value, rich text value and selected options.
    VALUE_KEYS = %i[V DV RV I].freeze
    # A widget's appearances and their state.
    APPEARANCE_KEYS = %i[AP AS].freeze
    # A default appearance names a font, a size and a colour: a few dozen bytes. Past these, its size is the default.
    MAX_DEFAULT_APPEARANCE_BYTES = 4096
    MAX_FONT_SIZE_POINTS = 1000

    # Draws field appearances with Gamba::Forms, its objects written by the block: the fill's, or a signature's.
    class Appearances
      include Gamba::Forms

      def initialize(&reference)
        @reference = reference
        @fonts = {TEXT_FONT.to_sym => yield({Type: :Font, Subtype: :Type1, BaseFont: :Helvetica, Encoding: :WinAnsiEncoding}, nil)}
      end

      def ref!(data, stream = nil)
        @reference.call(data, stream)
      end

      def acro_form
        {DR: {Font: @fonts}}
      end

      def find_font(name)
        (@fonts_by_name ||= {})[name] ||= Prawn::Document.new.find_font(name)
      end

      # Appearances drawn into an existing file, which Gamba does not hold to PDF/UA.
      def pdf_ua?
        false
      end

      def text(value, width, height, size, multiline:, cells:)
        text_field_appearance(value, width, height, size, multiline:, cells:)
      end

      # A list box shows every option the file gives: a character of another option that Helvetica cannot draw
      # shows as "?", and only the value set, the caller's own, raises.
      def list(options, value, width, height, size)
        list_appearance(options, value, width, height, size, drawn: options.map { (_1 == value) ? _1 : drawable(_1) })
      end

      def drawable(text)
        text.each_char.map { drawable_character?(_1) ? _1 : "?" }.join
      end

      def drawable_character?(character)
        form_text(character)
        true
      rescue Prawn::Errors::IncompatibleStringEncoding
        false
      end

      def string(text)
        field_text(text)
      end
    end

    def initialize(values, flatten:)
      super()
      raise ArgumentError, "values is #{values.inspect}: give a Hash of field names and values" unless values.is_a?(Hash)

      @values = values.transform_keys(&:to_s)
      @flatten = flatten
    end

    private

    # A filled form claims no PDF/UA conformance: the appearances Gamba draws are not tagged.
    def note_pdf_ua(_reader, _tagged, _bookmarks)
    end

    def finish_catalog(root)
      @page_copies = @kids
      form = value_of(root.data[:AcroForm])
      fields = form.is_a?(Hash) ? terminal_fields(form[:Fields], "", {}, 0) : {}
      unknown = @values.keys - fields.keys
      raise ArgumentError, "this PDF has no field #{unknown.map(&:inspect).join(", ")}: its fields are #{fields.keys.inspect}" unless unknown.empty?

      @appearances = Appearances.new { |data, stream| reference(data).tap { _1.stream = stream if stream } }
      @values.each { |name, value| fill(fields.fetch(name), value) }
      fields.each_value { |field| strip_actions(field) }
      if @flatten
        root.data.delete(:AcroForm)
        widgets = flatten_pages
        drop_object_references(widgets) if @structure
        return forget_values([*widgets.each_key, *fields.each_value.flat_map { [_1[:dictionary], *_1[:widgets]] }], widgets)
      end

      form[:NeedAppearances] = false if form.is_a?(Hash) && form.key?(:NeedAppearances)
    end

    # By full name, each field holding a value, with what it inherits from its parents (ISO 32000-1 §12.7.3.1).
    def terminal_fields(kids, prefix, inherited, depth)
      fields = {}
      return fields if depth > MAX_FIELD_DEPTH

      Array(value_of(kids)).each do |kid|
        dictionary = value_of(kid)
        next unless dictionary.is_a?(Hash)

        partial = dictionary[:T]
        name = partial ? [prefix, decode_leniently(partial.to_s)].reject(&:empty?).join(".") : prefix
        own = inherited.merge(dictionary.slice(:FT, :Ff, :DA, :Opt, :MaxLen))
        children = Array(value_of(dictionary[:Kids])).select { value_of(_1).is_a?(Hash) && value_of(_1)[:T] }
        if children.empty?
          widgets = Array(value_of(dictionary[:Kids])).filter_map { value_of(_1) if value_of(_1).is_a?(Hash) }
          fields[name] = {dictionary:, widgets: widgets.empty? ? [dictionary] : widgets, **own}
        else
          fields.merge!(terminal_fields(dictionary[:Kids], name, own, depth + 1))
        end
      end
      fields
    end

    def fill(field, value)
      case field[:FT]
      when TEXT then fill_text(field, value)
      when BUTTON then fill_button(field, value)
      when CHOICE then fill_choice(field, value)
      else raise ArgumentError, "field of kind #{field[:FT].inspect} cannot be filled"
      end
    end

    def fill_text(field, value)
      flags = field[:Ff].to_i
      text = value.to_s
      password = flags.anybits?(Forms::PASSWORD)
      # A password is drawn as asterisks and never stored (ISO 32000-1 §12.7.4.3, Table 228), as text_field does.
      if password
        field[:dictionary].delete(:V)
      else
        field[:dictionary][:V] = @appearances.string(text)
      end
      shown = password ? "*" * text.length : text
      max_length = value_of(field[:MaxLen])
      # A crafted file's MaxLen may be anything: the value is then drawn on one line, not in cells.
      cells = max_length if flags.anybits?(Forms::COMB) && max_length.is_a?(Integer) && max_length.positive?
      each_widget(field) do |widget, width, height|
        widget[:AP] = {N: @appearances.text(shown, width, height, font_size(field, widget), multiline: flags.anybits?(Forms::MULTILINE), cells:)}
      end
    end

    # A check box takes true or false; radio buttons, the state of the button to turn on.
    def fill_button(field, value)
      radio = field[:Ff].to_i.anybits?(Forms::RADIO)
      states = field[:widgets].flat_map { on_states(_1) }.uniq
      state = if radio
        raise ArgumentError, "#{value.inspect} is none of the radio buttons' states, #{states.map(&:to_s).inspect}" unless states.map(&:to_s).include?(value.to_s)

        value.to_s.to_sym
      else
        value ? (states.first || :Yes) : OFF
      end
      field[:dictionary][:V] = state
      field[:widgets].each { |widget| widget[:AS] = on_states(widget).include?(state) ? state : OFF }
    end

    def fill_choice(field, value)
      options = Array(value_of(field[:Opt])).map { decode_leniently(Array(value_of(_1)).last.to_s) }
      raise ArgumentError, "#{value.inspect} is none of the options, #{options.inspect}" unless options.include?(value.to_s)

      field[:dictionary][:V] = @appearances.string(value.to_s)
      combo = field[:Ff].to_i.anybits?(Forms::COMBO)
      each_widget(field) do |widget, width, height|
        size = font_size(field, widget)
        widget[:AP] = {N: combo ? @appearances.text(value.to_s, width, height, size, multiline: false, cells: nil) : @appearances.list(options, value.to_s, width, height, size)}
      end
    end

    def each_widget(field)
      field[:widgets].each do |widget|
        left, bottom, right, top = rectangle(widget)
        yield widget, (right - left).abs, (top - bottom).abs
      end
    end

    def on_states(widget)
      normal = value_of(value_of(widget[:AP])&.[](:N))
      (normal.is_a?(Hash) && !normal.is_a?(PDF::Core::Reference)) ? normal.keys.map(&:to_sym) - [OFF] : []
    end

    # The size of the widget's default appearance, or its field's, which it inherits (ISO 32000-1 §12.7.3.3); 10
    # where it lets viewers choose.
    # Read token by token, in time linear in its length: a pattern scanning for the number before Tf rescans each
    # run of digits from every position, quadratic on a crafted one. Tokens end at PDF whitespace and delimiters, and
    # a comment runs to the end of its line (ISO 32000-1 §7.2.2, §7.2.3).
    def font_size(field, widget)
      appearance = (value_of(widget[:DA]) || field[:DA]).to_s.b
      return DEFAULT_SIZE if appearance.bytesize > MAX_DEFAULT_APPEARANCE_BYTES

      tokens = appearance.gsub(/%[^\r\n]*/, " ").scan(%r{/?[^\0\t\n\f\r ()<>\[\]{}/%]+})
      index = tokens.rindex("Tf")
      size = Float(tokens[index - 1].delete_suffix("."), exception: false) if index&.positive?
      (size&.positive? && size <= MAX_FONT_SIZE_POINTS) ? size : DEFAULT_SIZE
    end

    def strip_actions(field)
      [field[:dictionary], *field[:widgets]].each { _1.delete(:AA) }
    end

    # Each widget's appearance drawn where it sits, through the matrix that fits its box into its rectangle; the
    # widgets and the form go.
    def flatten_pages
      flattened = {}.compare_by_identity
      @page_copies.each do |page|
        annotations = value_of(page.data[:Annots])
        next unless annotations.is_a?(Array)

        widgets, others = annotations.partition { value_of(_1).is_a?(Hash) && value_of(_1)[:Subtype] == WIDGET }
        next if widgets.empty?

        widgets.each { flattened[value_of(_1)] = true }
        drawing = +"Q\n"
        xobjects = {}
        widgets.each_with_index do |widget, index|
          dictionary = value_of(widget)
          next if dictionary[:F].to_i.anybits?(HIDDEN)

          form = appearance(dictionary)
          next unless form

          name = :"Flat#{index}"
          xobjects[name] = form
          drawing << "q\n#{PDF::Core.real_params(placement(form, rectangle(dictionary)))} cm\n/#{name} Do\nQ\n"
        end
        others.empty? ? page.data.delete(:Annots) : page.data[:Annots] = others
        resources = value_of(page.data[:Resources]).dup || {}
        resources[:XObject] = (value_of(resources[:XObject]) || {}).merge(xobjects)
        page.data[:Resources] = resources
        opening = reference({}).tap { _1.stream = +"q\n" }
        closing = reference({}).tap { _1.stream = drawing }
        page.data[:Contents] = [opening, *Array(value_of(page.data[:Contents])), closing]
      end
      flattened
    end

    # What flattened fields held goes from their dictionaries and those of their parents, and the appearances drawn into
    # their pages from the widgets flattened: a link or a bookmark acting on a field still leads to it. A widget left on
    # its page, not flattened, keeps its appearance.
    def forget_values(dictionaries, flattened)
      forgotten = {}.compare_by_identity
      dictionaries.each do |dictionary|
        MAX_FIELD_DEPTH.times do
          break unless dictionary.is_a?(Hash) && !forgotten.key?(dictionary)

          forgotten[dictionary] = true
          VALUE_KEYS.each { dictionary.delete(_1) }
          APPEARANCE_KEYS.each { dictionary.delete(_1) } if flattened.key?(dictionary)
          dictionary = value_of(dictionary[:Parent])
        end
      end
    end

    # A flattened widget leaves the structure tree too: an object reference to it would still write it, and its field's
    # value with it. An element it leaves empty goes, as does its parent tree key.
    def drop_object_references(widgets)
      elements = structure_elements(@structure[:kids], {}.compare_by_identity, 0)
      emptied = {}.compare_by_identity
      elements.each_key do |element|
        kids = element[:K]
        next unless kids.is_a?(Array)

        element[:K] = kids.reject { |kid| (kid = value_of(kid)).is_a?(Hash) && content_reference?(kid) && widgets.key?(value_of(kid[:Obj])) }
        emptied[element] = true if element[:K].empty? && !kids.empty?
      end
      drop_emptied_elements(elements, emptied)
      keys = widgets.each_key.filter_map { _1[:StructParent] }.to_set
      nums = @structure[:nums]
      0.step(nums.size - 2, 2) { nums[_1 + 1] = nil if keys.include?(nums[_1]) }
      @structure[:parent_tree].data[:Nums] = parent_tree_numbers
    end

    # Elements left empty go from their parents, which go too when left empty in turn.
    def drop_emptied_elements(elements, emptied)
      until emptied.empty?
        @structure[:kids].reject! { emptied.key?(value_of(_1)) }
        emptied = elements.each_key.each_with_object({}.compare_by_identity) do |element, found|
          kids = element[:K]
          next unless kids.is_a?(Array) && !kids.empty?

          element[:K] = kids.reject { emptied.key?(value_of(_1)) }
          found[element] = true if element[:K].empty?
        end
      end
    end

    def appearance(widget)
      normal = value_of(value_of(widget[:AP])&.[](:N))
      normal = value_of(normal[widget[:AS].to_s.to_sym] || normal[widget[:AS]]) if normal.is_a?(Hash)
      (normal.is_a?(PDF::Core::Reference) && normal.stream?) ? normal : nil
    end

    # ISO 32000-1 §12.5.5: the form's box through its matrix, fitted into the annotation's rectangle.
    def placement(form, rectangle)
      left, bottom, right, top = Array(value_of(form.data[:BBox])).map { numeric(value_of(_1)) || 0 }
      matrix = Array(value_of(form.data[:Matrix])).map { numeric(value_of(_1)) }
      matrix = [1.0, 0.0, 0.0, 1.0, 0.0, 0.0] unless matrix.size == 6 && matrix.all?
      corners = [[left, bottom], [right, bottom], [left, top], [right, top]].map { |x, y| apply(matrix, x, y) }
      xs, ys = corners.transpose
      width = xs.max - xs.min
      height = ys.max - ys.min
      rect_left, rect_bottom, rect_right, rect_top = rectangle
      scale_x = width.zero? ? 1.0 : (rect_right - rect_left) / width
      scale_y = height.zero? ? 1.0 : (rect_top - rect_bottom) / height
      [scale_x, 0.0, 0.0, scale_y, rect_left - (xs.min * scale_x), rect_bottom - (ys.min * scale_y)]
    end

    def rectangle(widget)
      values = Array(value_of(widget[:Rect])).map { numeric(value_of(_1)) || 0.0 }
      left, right = [values[0] || 0.0, values[2] || 0.0].minmax
      bottom, top = [values[1] || 0.0, values[3] || 0.0].minmax
      [left, bottom, right, top]
    end
  end
end
