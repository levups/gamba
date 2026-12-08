# frozen_string_literal: true

module Gamba
  # Interactive form fields (ISO 32000-1 §12.7): text, check boxes, radio buttons and choices a reader fills in. Each
  # widget carries its own appearance, so every viewer shows the field the same way without regenerating it; text is
  # in Helvetica, a standard font, unless font: names another, embedded as the document's text embeds it; check marks
  # and radio dots are paths. A tagged or PDF/A document, whose fonts are embedded, draws text in its current font
  # rather than Helvetica. Positions are those of Prawn's boxes: at: is the
  # top left corner, in the current bounding box. tooltip: names the field, as viewers show it on hover and screen
  # readers speak it; a tagged document puts each widget in a Form element where it is drawn, and PDF/UA asks for
  # the tooltip.
  module Forms
    # Field flags (ISO 32000-1 tables 226, 228, 230 and 231).
    MULTILINE = 1 << 12
    PASSWORD = 1 << 13
    COMB = 1 << 24
    NO_TOGGLE_TO_OFF = 1 << 14
    RADIO = 1 << 15
    RADIOS_IN_UNISON = 1 << 25
    COMBO = 1 << 17
    EDIT = 1 << 18
    # What a field holds for all its widgets; the rest of a field written with its widget in one dictionary is the
    # widget's (ISO 32000-1 §12.7.3.1).
    FIELD_KEYS = %i[FT Ff T TU V MaxLen Opt].freeze
    # Annotation flag 3, Print.
    PRINT = 4
    PADDING = 2
    BORDER = "0.5 0.5 0.5 RG"
    TEXT_FONT = "Helv"
    CHECK_FONT = "ZaDb"
    # ZapfDingbats' check mark, ✔, and bullet, ●.
    CHECK = "4"
    BULLET = "l"

    # The embedded font a field draws its text in: its subsets, as the font splits characters into them, named in
    # the appearance's resources and in the form's, where the field's default appearance points to the first.
    class EmbeddedFont
      LINE_BREAKS = "\r\n"

      attr_reader :resources

      def initialize(font)
        @font = font
        @resources = {}
        @current = nil
      end

      def setting(size)
        "/#{use(0)} #{PDF::Core.real(size)} Tf"
      end

      # The value's text in the font: a character it has no glyph for raises rather than show nothing.
      def text(value)
        text = @font.normalize_encoding(value.to_s)
        return text if @font.glyphs_present?(text.delete(LINE_BREAKS))

        missing = text.each_char.reject { LINE_BREAKS.include?(_1) || @font.glyphs_present?(_1) }.tap(&:uniq!).join
        raise Prawn::Errors::IncompatibleStringEncoding, "the field's font (#{@font.basename.delete("\0")}) has no glyph for #{missing.inspect}, in #{value.to_s.inspect}"
      end

      def width_of(text, size)
        @font.compute_width_of(text, size:)
      end

      # A text object starts in the first subset, the one setting selects.
      def begin_text
        @current = 0
      end

      def show(text, size)
        @font.encode_text(text).map do |subset, bytes|
          switch = (subset == @current) ? "" : "/#{use(subset)} #{PDF::Core.real(size)} Tf\n"
          @current = subset
          "#{switch}#{PDF::Core.serialize(PDF::Core::LiteralString.new(bytes.b))} Tj\n"
        end.join
      end

      private

      def use(subset)
        name = @font.identifier_for(subset)
        @resources[name] ||= @font.reference_for(subset)
        name
      end
    end

    # Checks shared with the native layout's fields (Gamba::Layout::Field), which run them when a box is described.
    def self.check_name(name)
      raise ArgumentError, "name is #{name.inspect}: give a non-empty String" unless name.is_a?(String) && !name.empty?
    end

    def self.check_text(value, comb:, max_length:)
      raise ArgumentError, "comb needs max_length, the number of cells" if comb && !max_length
      raise ArgumentError, "value is longer than max_length, #{max_length}" if value && max_length && value.length > max_length
    end

    def self.check_tooltip(tooltip)
      return if tooltip.nil? || (tooltip.is_a?(String) && tooltip.valid_encoding?)

      raise ArgumentError, "tooltip is #{tooltip.inspect}: give the String a reader hears for the field"
    end

    def self.check_choice(options, value)
      raise ArgumentError, "options is #{options.inspect}: give an Array of Strings" unless options.is_a?(Array) && !options.empty? && options.all?(String)
      raise ArgumentError, "value is #{value.inspect}: one of the options" unless value.nil? || options.include?(value)
    end

    # A text field: one line, or multiline: true; password: true shows asterisks; comb: true spreads max_length
    # characters over as many cells. value is the text shown and sent. font: the font of its text, a family or a
    # file as Prawn's font takes them.
    def text_field(name, at:, width:, height:, value: nil, size: 10, multiline: false, password: false, comb: false, max_length: nil, tooltip: nil, font: nil)
      Forms.check_text(value, comb:, max_length:)
      field_font = field_font(font)
      named = field_font && EmbeddedFont.new(field_font)
      flags = (multiline ? MULTILINE : 0) | (password ? PASSWORD : 0) | (comb ? COMB : 0)
      field = {FT: :Tx, Ff: flags, DA: text_appearance_setting(size, named), MaxLen: max_length}
      field[:V] = field_text(value) if value && !password
      shown = password ? value && ("*" * value.length) : value
      add_field(name, at, width, height, field, tooltip) do |form_width, form_height|
        text_field_appearance(shown, form_width, form_height, size, multiline:, cells: comb && max_length, font: field_font).tap { add_form_fonts(named) if named }
      end
    end

    # A check box, ticked when checked: true, sending "Yes" then.
    def check_box(name, at:, size: 12, checked: false, tooltip: nil)
      state = checked ? :Yes : :Off
      add_field(name, at, size, size, {FT: :Btn, V: state, AS: state, DA: PDF::Core::LiteralString.new("/#{CHECK_FONT} 0 Tf 0 g"), MK: {CA: PDF::Core::LiteralString.new(CHECK)}}, tooltip) do |width, height|
        {Yes: mark_appearance(CHECK, width, height), Off: box_appearance(width, height)}
      end
    end

    # Radio buttons sharing one name, one per value at its top left corner, the one of selected on: choosing one
    # turns the others off.
    def radio_buttons(name, buttons:, size: 12, selected: nil, tooltip: nil)
      raise ArgumentError, "buttons is #{buttons.inspect}: give each value its top left corner, {\"yes\" => [x, y]}" unless buttons.is_a?(Hash) && !buttons.empty?
      raise ArgumentError, "selected is #{selected.inspect}: one of #{buttons.keys.inspect}" unless selected.nil? || buttons.key?(selected)

      parent = radio_group(name, tooltip)
      parent.data[:V] = selected.to_s.to_sym if selected
      buttons.each { |value, corner| radio_widget(name, parent, value.to_s.to_sym, corner, size, value == selected) }
      add_to_form(name, parent)
    end

    # A list of options to choose one from: a dropdown, or a list box with list: true. value is the option chosen.
    def choice_field(name, at:, width:, height:, options:, value: nil, size: 10, list: false, tooltip: nil, font: nil)
      Forms.check_choice(options, value)
      field_font = field_font(font)
      named = field_font && EmbeddedFont.new(field_font)
      field = {FT: :Ch, Ff: list ? 0 : COMBO, Opt: options.map { field_text(_1) }, DA: text_appearance_setting(size, named)}
      field[:V] = field_text(value) if value
      add_field(name, at, width, height, field, tooltip) do |form_width, form_height|
        appearance = list ? list_appearance(options, value, form_width, form_height, size, font: field_font) : text_field_appearance(value, form_width, form_height, size, font: field_font)
        add_form_fonts(named) if named
        appearance
      end
    end

    private

    # The font of a field's text: the one font: names, or in a tagged or PDF/A document the current one; nil for
    # Helvetica, which fields write as they always have. Other standard fonts are refused: Helvetica is the one font
    # a field may name without embedding it, and not under PDF/A or PDF/UA, where a reader typing in the field would
    # draw in it, even with no value written.
    def field_font(name)
      chosen = if name
        find_font(name.to_s)
      elsif tagged? || pdf_a?
        begin
          font
        rescue Prawn::Errors::PdfUaViolation, Prawn::Errors::PdfAViolation
          nil
        end
      end
      return chosen unless chosen.nil? || chosen.is_a?(Prawn::Fonts::AFM)
      if chosen.nil? || chosen.name == "Helvetica" || !name
        form_helvetica if pdf_a? || pdf_ua?
        return nil
      end

      raise ArgumentError, "font is #{name.inspect}: a field draws in Helvetica or in an embedded font, TrueType or OpenType"
    end

    # What the native layout writes its fields within: a field named like one already written is that field, given
    # one more widget, so a footer's field is one field across the pages; a different kind of field raises.
    def joining_fields
      @joining_fields = true
      yield
    ensure
      @joining_fields = false
    end

    # One radio button of the group name, which its first button starts: the native layout places them one by one.
    # A value already in the group raises on the same page; on another, a footer's for instance, it turns on and off
    # with the first. The group's tooltip is the first one a button gives, and another button gives the same or none.
    def add_radio_button(name, value, corner, size, selected, tooltip = nil)
      state = value.to_sym
      group = form_fields[name]
      check_forms_allowed(name, tooltip, named: group&.data&.key?(:TU))
      raise ArgumentError, "a field named #{name.inspect} is already written, and it is not radio buttons: give each field its own name" if group && !radio_group?(group)
      if tooltip && group&.data&.key?(:TU) && group.data[:TU] != field_text(tooltip)
        raise ArgumentError, "the radio buttons #{name.inspect} already have a tooltip: give it to one button, or the same to each"
      end

      group ||= radio_group(name, tooltip)
      same_value = group.data[:Kids].select { _1.data[:AP][:N].key?(state) }
      drawn = drawn_here(same_value, widget_rectangle(corner, size, size))
      return drawn if drawn
      raise ArgumentError, "the radio buttons #{name.inspect} already have a button #{value.inspect} on this page: give each its own value" if same_value.any? { _1.data[:P] == page.dictionary }
      if selected && ![:Off, state].include?(group.data[:V])
        raise ArgumentError, "the radio buttons #{name.inspect} already have a button selected, #{group.data[:V].to_s.inspect}: select one"
      end

      group.data[:Ff] |= RADIOS_IN_UNISON unless same_value.empty?
      group.data[:TU] ||= field_text(tooltip) if tooltip
      widget = radio_widget(name, group, state, corner, size, group.data[:V] == state)
      select_radio(group, state) if selected
      add_to_form(name, group) unless form_fields.key?(name)
      widget
    end

    # The group's value, and each of its buttons on or off by it: those of the value already written included.
    def select_radio(group, state)
      group.data[:V] = state
      group.data[:Kids].each { _1.data[:AS] = _1.data[:AP][:N].key?(state) ? state : :Off }
    end

    def radio_group?(field)
      field.data[:FT] == :Btn && field.data[:Ff].to_i.anybits?(RADIO)
    end

    def radio_group(name, tooltip)
      check_forms_allowed(name, tooltip)
      group = ref!(FT: :Btn, Ff: RADIO | NO_TOGGLE_TO_OFF, T: field_text(name), V: :Off, Kids: [])
      group.data[:TU] = field_text(tooltip) if tooltip
      group
    end

    # The fields of the document by name, the first of a name where Prawn's calls wrote two.
    def form_fields
      @form_fields ||= {}
    end

    def add_to_form(name, field)
      acro_form[:Fields] << field
      form_fields[name] ||= field
      field
    end

    def radio_widget(name, parent, state, corner, size, on)
      widget = form_widget("the radio button #{state.to_s.inspect} of #{name.inspect}", corner, size, size, Parent: parent, AS: on ? state : :Off, MK: {CA: PDF::Core::LiteralString.new(BULLET)}) do |button|
        button.data[:AP] = {N: {state => mark_appearance(BULLET, size, size, round: true), :Off => box_appearance(size, size, round: true)}}
      end
      parent.data[:Kids] << widget
      widget
    end

    # named: the field already has its tooltip.
    def check_forms_allowed(name, tooltip, named: false)
      Forms.check_tooltip(tooltip)
      return unless pdf_ua? && !named && !Tagging.visible_text?(tooltip)

      raise Prawn::Errors::PdfUaViolation, "PDF/UA names each form field for screen readers: give the field #{name.inspect} " \
        "tooltip: \"…\", the name a reader hears, not #{tooltip.inspect}"
    end

    # The field and its widget in one dictionary, its appearance the block's: a form, or forms by state.
    def add_field(name, corner, width, height, field, tooltip, &)
      Forms.check_name(name)
      check_forms_allowed(name, tooltip)
      field = {T: field_text(name), TU: tooltip && field_text(tooltip), **field}.compact
      existing = form_fields[name] if @joining_fields
      return join_field(name, existing, corner, width, height, field, &) if existing

      widget = form_widget("the field #{name.inspect}", corner, width, height, **field) { _1.data[:AP] = {N: yield(width, height)} }
      add_to_form(name, widget)
    end

    # One more widget for the field name, unless one is already drawn here.
    def join_field(name, existing, corner, width, height, field)
      kept = existing.data.slice(*FIELD_KEYS)
      given = field.slice(*FIELD_KEYS)
      unless PDF::Core.pdf_object(kept.except(:T)) == PDF::Core.pdf_object(given.except(:T))
        raise ArgumentError, "a field named #{name.inspect} is already written, of another kind or with other settings or value: give each field its own name, or the same settings"
      end

      drawn = drawn_here(existing.data[:Kids] || [existing], widget_rectangle(corner, width, height))
      return drawn if drawn

      parent = existing.data[:Kids] ? existing : split_field(name, existing)
      widget = form_widget("the field #{name.inspect}", corner, width, height, Parent: parent, **field.except(*FIELD_KEYS)) { _1.data[:AP] = {N: yield(width, height)} }
      parent.data[:Kids] << widget
      widget
    end

    # A field written with its widget in one dictionary becomes a field with its widgets as kids.
    def split_field(name, merged)
      parent = ref!(merged.data.slice(*FIELD_KEYS).merge(Kids: [merged]))
      FIELD_KEYS.each { merged.data.delete(_1) }
      merged.data[:Parent] = parent
      fields = acro_form[:Fields]
      fields[fields.index { _1.equal?(merged) }] = parent
      form_fields[name] = parent
    end

    # The widget already at rectangle on this page, as when a footer is drawn again for a document rendered twice.
    def drawn_here(widgets, rectangle)
      widgets.find { _1.data[:P] == page.dictionary && _1.data[:Rect] == rectangle }
    end

    def widget_rectangle(corner, width, height)
      x, y = corner
      left = x + bounds.absolute_left
      top = y + bounds.absolute_bottom
      [left, top - height, left + width, top]
    end

    # A widget annotation on the page, in its own Form element when the document is tagged. The block gives it its
    # appearance before it joins the page: one whose value cannot be drawn raises, and leaves the page, the form
    # and the structure as they were, its object emptied.
    def form_widget(description, corner, width, height, **entries)
      rectangle = widget_rectangle(corner, width, height)
      tag_widget(description) do
        widget = ref!(Type: :Annot, Subtype: :Widget, Rect: rectangle, F: PRINT, P: page.dictionary, **entries)
        begin
          yield widget
        rescue
          widget.data.clear
          raise
        end
        (page.dictionary.data[:Annots] ||= []) << widget
        widget
      end
    end

    # The document's form: its fields, and the fonts their appearances and readers' edits use.
    def acro_form
      @acro_form ||= begin
        fonts = {TEXT_FONT.to_sym => ref!(Type: :Font, Subtype: :Type1, BaseFont: :Helvetica, Encoding: :WinAnsiEncoding),
                 CHECK_FONT.to_sym => ref!(Type: :Font, Subtype: :Type1, BaseFont: :ZapfDingbats)}
        form = {Fields: [], DR: {Font: fonts}, DA: PDF::Core::LiteralString.new("/#{TEXT_FONT} 0 Tf 0 g")}
        @root.data[:AcroForm] = ref!(form)
        form
      end
    end

    # embedded: the EmbeddedFont the default appearance names, which the caller adds to the form's fonts once the
    # field's appearance is drawn; nil for Helvetica.
    def text_appearance_setting(size, embedded = nil)
      return PDF::Core::LiteralString.new("/#{TEXT_FONT} #{PDF::Core.real(size)} Tf 0 g") unless embedded

      PDF::Core::LiteralString.new("#{embedded.setting(size)} 0 g")
    end

    # The form's resources name the subsets of a field's font, which readers look its default appearance up in.
    def add_form_fonts(embedded)
      acro_form[:DR][:Font].merge!(embedded.resources) { |_name, kept, _given| kept }
    end

    # Text as PDF strings take it: PDFDocEncoding where it fits, UTF-16 otherwise.
    def field_text(text)
      text = text.to_s
      return PDF::Core::LiteralString.new(text) if text.ascii_only?

      PDF::Core::ByteString.new("\xFE\xFF".b + text.encode(::Encoding::UTF_16BE).b)
    end

    def form_xobject(width, height, content, fonts: {})
      resources = fonts.empty? ? {} : {Font: fonts}
      ref!({Type: :XObject, Subtype: :Form, BBox: [0, 0, width, height], Resources: resources}, content)
    end

    def form_helvetica
      @form_helvetica ||= find_font("Helvetica")
    rescue Prawn::Errors::PdfUaViolation, Prawn::Errors::PdfAViolation => e
      standard = e.is_a?(Prawn::Errors::PdfUaViolation) ? "PDF/UA" : "PDF/A"
      raise e.class, "#{standard} embeds every font, and this field would draw its text, and what readers type in it, in Helvetica, which is not " \
        "embedded: give it font: a TrueType or OpenType font, or set one as the document's current font"
    end

    def form_fonts(name)
      {name.to_sym => acro_form[:DR][:Font][name.to_sym]}
    end

    # The value's text, Windows-1252 as Helvetica draws it, or in the embedded font: a character outside raises
    # rather than show nothing.
    def form_text(text, embedded = nil)
      return embedded.text(text) if embedded

      begin
        form_helvetica.normalize_encoding(text.to_s)
      rescue Prawn::Errors::IncompatibleStringEncoding
        raise Prawn::Errors::IncompatibleStringEncoding, "#{text.inspect} has characters Helvetica, the form fields' font, cannot draw"
      end
    end

    # font: the embedded font to draw in, nil for Helvetica.
    def text_field_appearance(value, width, height, size, multiline: false, cells: nil, font: nil)
      embedded = font && EmbeddedFont.new(font)
      content = "#{BORDER}\n0.5 0.5 #{PDF::Core.real(width - 1)} #{PDF::Core.real(height - 1)} re S\n/Tx BMC\n"
      if value && !value.empty?
        text = form_text(value, embedded)
        content << "q\n1 1 #{PDF::Core.real(width - 2)} #{PDF::Core.real(height - 2)} re W n\nBT\n#{form_text_setting(size, embedded)} 0 g\n"
        if cells
          cell = width.to_f / cells
          text.each_char.with_index do |character, index|
            x = (cell * index) + ((cell - form_width_of(character, size, embedded)) / 2)
            content << "1 0 0 1 #{PDF::Core.real(x)} #{PDF::Core.real(form_baseline(height, size))} Tm\n" << form_show(character, size, embedded)
          end
        elsif multiline
          leading = size * 1.15
          content << "#{PDF::Core.real(leading)} TL\n#{PADDING} #{PDF::Core.real(height - PADDING - size)} Td\n"
          form_lines(text, width - (2 * PADDING), size, embedded).each_with_index { |line, index| content << (index.zero? ? "" : "T*\n") << form_show(line, size, embedded) }
        else
          content << "#{PADDING} #{PDF::Core.real(form_baseline(height, size))} Td\n" << form_show(text, size, embedded)
        end
        content << "ET\nQ\n"
      end
      content << "EMC\n"
      form_xobject(width, height, content, fonts: appearance_fonts(embedded))
    end

    def list_appearance(options, value, width, height, size, font: nil)
      embedded = font && EmbeddedFont.new(font)
      content = "#{BORDER}\n0.5 0.5 #{PDF::Core.real(width - 1)} #{PDF::Core.real(height - 1)} re S\n/Tx BMC\nq\n1 1 #{PDF::Core.real(width - 2)} #{PDF::Core.real(height - 2)} re W n\n"
      leading = size * 1.15
      options.each_with_index do |option, index|
        top = height - PADDING - (leading * index)
        break if top - leading < 0

        if option == value
          content << "0.6 0.75 0.9 rg\n1 #{PDF::Core.real(top - leading)} #{PDF::Core.real(width - 2)} #{PDF::Core.real(leading)} re f\n"
        end
        text = form_text(option, embedded)
        content << "BT\n#{form_text_setting(size, embedded)} 0 g\n#{PADDING} #{PDF::Core.real(top - size)} Td\n" << form_show(text, size, embedded) << "ET\n"
      end
      content << "Q\nEMC\n"
      form_xobject(width, height, content, fonts: appearance_fonts(embedded))
    end

    # The font selected as a text object starts.
    def form_text_setting(size, embedded)
      return "/#{TEXT_FONT} #{PDF::Core.real(size)} Tf" unless embedded

      embedded.begin_text
      embedded.setting(size)
    end

    def form_show(text, size, embedded)
      embedded ? embedded.show(text, size) : "#{form_string(text)} Tj\n"
    end

    def form_width_of(text, size, embedded)
      embedded ? embedded.width_of(text, size) : form_helvetica.compute_width_of(text, size:)
    end

    # The fonts an appearance draws in, which the form's resources name too.
    def appearance_fonts(embedded)
      return form_fonts(TEXT_FONT) unless embedded

      add_form_fonts(embedded)
      embedded.resources
    end

    # A check mark or a dot drawn as paths, which no viewer lacks a font for.
    def mark_appearance(mark, width, height, round: false)
      content = +form_border(width, height, round)
      if mark == CHECK
        points = [[0.22, 0.52], [0.42, 0.3], [0.78, 0.74]].map { |x, y| "#{PDF::Core.real(x * width)} #{PDF::Core.real(y * height)}" }
        content << "0 G\n#{PDF::Core.real([width, height].min * 0.12)} w\n1 J\n1 j\n#{points[0]} m\n#{points[1]} l\n#{points[2]} l\nS\n"
      else
        content << "0 g\n" << form_circle(width / 2.0, height / 2.0, [width, height].min * 0.25) << "f\n"
      end
      form_xobject(width, height, content)
    end

    def box_appearance(width, height, round: false)
      form_xobject(width, height, form_border(width, height, round))
    end

    def form_border(width, height, round)
      return "#{BORDER}\n0.5 0.5 #{PDF::Core.real(width - 1)} #{PDF::Core.real(height - 1)} re S\n" unless round

      "#{BORDER}\n#{form_circle(width / 2.0, height / 2.0, ([width, height].min - 1) / 2.0)}S\n"
    end

    def form_circle(center_x, center_y, radius)
      kappa = radius * 0.5523
      [
        "#{PDF::Core.real(center_x + radius)} #{PDF::Core.real(center_y)} m",
        form_curve(center_x + radius, center_y + kappa, center_x + kappa, center_y + radius, center_x, center_y + radius),
        form_curve(center_x - kappa, center_y + radius, center_x - radius, center_y + kappa, center_x - radius, center_y),
        form_curve(center_x - radius, center_y - kappa, center_x - kappa, center_y - radius, center_x, center_y - radius),
        form_curve(center_x + kappa, center_y - radius, center_x + radius, center_y - kappa, center_x + radius, center_y)
      ].join("\n") + "\n"
    end

    def form_curve(*points)
      "#{points.map { PDF::Core.real(_1) }.join(" ")} c"
    end

    # The baseline that centres a line of Helvetica in the field's height.
    def form_baseline(height, size)
      (height - (size * 0.72)) / 2
    end

    def form_lines(text, width, size, embedded = nil)
      text.split(/\r\n|\r|\n/, -1).flat_map do |paragraph|
        words = paragraph.split(" ")
        next [+""] if words.empty?

        words.each_with_object([+""]) do |word, lines|
          candidate = lines.last.empty? ? word : "#{lines.last} #{word}"
          if form_width_of(candidate, size, embedded) <= width || lines.last.empty?
            lines[-1] = candidate
          else
            lines << word
          end
        end
      end
    end

    def form_string(text)
      PDF::Core.serialize(PDF::Core::LiteralString.new(text.b))
    end
  end
end
