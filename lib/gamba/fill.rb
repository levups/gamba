# frozen_string_literal: true

module Gamba
  # Sets the values of an existing PDF's form fields, with appearances Gamba draws as it does for the fields it writes,
  # or with flatten: true, draws them into their pages and leaves no form. The source's JavaScript actions are dropped.
  class Fill < Combine
    WIDGET = PDF::Core::Name.new(value: "Widget")
    TEXT = PDF::Core::Name.new(value: "Tx")
    BUTTON = PDF::Core::Name.new(value: "Btn")
    CHOICE = PDF::Core::Name.new(value: "Ch")
    PDF_A_INTENT = PDF::Core::Name.new(value: "GTS_PDFA1")
    PDF_A_IDENTIFICATION = "http://www.aiim.org/pdfa/ns/id/"
    PDF_UA_IDENTIFICATION = "http://www.aiim.org/pdfua/ns/id/"
    # What PDF/X, PDF/VT and PDF/E name their claims, in the information dictionary or the XMP metadata.
    OTHER_STANDARDS = /GTS_PDF[XV]|ISO_PDFE/n
    # Elements within elements in an XMP packet, at most: x:xmpmeta, rdf:RDF, rdf:Description and a few for values.
    MAX_XMP_DEPTH = 32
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
    # The name Gamba gives the font readers type a field's text in (Prawn::Fonts::TTF#typing_font_name).
    TYPING_FONT_NAME = /\AF\d+\.WinAnsi\z/
    # That name in a default appearance, ended by white space or a delimiter.
    TYPING_FONT_TOKEN = %r{/(F\d+\.WinAnsi)(?=[\0\t\n\f\r ()<>\[\]{}/%]|\z)}n

    # A document lending a font file its loading and subsetting: the objects the font embeds are written by the
    # block, into the filled PDF, once every value is drawn. taken: font names the form uses already, which the
    # font's skip, by the numbers of those named F<number>.<subset>, as the font's own are: looked up in a set, a
    # crafted form naming thousands of fonts costs no more than one.
    class FontHost < Prawn::Document
      def initialize(taken, &reference)
        super(&nil)
        @taken_numbers = taken.filter_map { _1.to_s[/\AF(\d+)\./, 1]&.to_i }.to_set
        @reference = reference
        @embedding = []
      end

      def ref!(data, stream = nil)
        @reference ? @reference.call(data, stream) : super
      end

      def before_render(&block)
        @reference ? @embedding << block : super
      end

      def embed_fonts
        @embedding.each(&:call)
      end

      private

      def font_number_taken?(number)
        @taken_numbers&.include?(number) || super
      end
    end

    # Draws field appearances with Gamba::Forms, its objects written by the block: the fill's, or a signature's.
    # font: a TrueType or OpenType file drawn in and embedded instead of Helvetica; taken: the names of the form's
    # fonts, which its own avoid.
    class Appearances
      include Gamba::Forms

      attr_reader :font

      def initialize(font: nil, taken: [], &reference)
        @reference = reference
        @fonts = {TEXT_FONT.to_sym => yield({Type: :Font, Subtype: :Type1, BaseFont: :Helvetica, Encoding: :WinAnsiEncoding}, nil)}
        return unless font

        @host = FontHost.new(taken.map(&:to_sym) + @fonts.keys, &reference)
        @font = @host.find_font(font.to_s)
        raise ArgumentError, "font is #{font.inspect}: give a TrueType or OpenType file, which the filled values embed" if @font.is_a?(Prawn::Fonts::AFM)
      end

      # The fonts the appearances drew in, embedded with the glyphs they used.
      def finish
        @host&.embed_fonts
      end

      # The default appearance of a field drawn in font, and the form's fonts it names, which hold every subset
      # drawn in.
      def setting(size)
        named = EmbeddedFont.new(@font)
        text_appearance_setting(size, named).tap { add_form_fonts(named) }
      end

      def form_fonts_used
        @fonts.except(TEXT_FONT.to_sym)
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
        text_field_appearance(value, width, height, size, multiline:, cells:, font: @font)
      end

      def signature(signing, box)
        signature_appearance(signing, box)
      end

      # A list box shows every option the file gives: a character of another option that the font, Helvetica or
      # font:, cannot draw shows as "?", and only the value set, the caller's own, raises.
      def list(labels, selected, width, height, size)
        drawn = labels.map.with_index { |label, index| (index == selected) ? label : drawable(label) }
        list_appearance(labels.each_index, selected, width, height, size, font: @font, drawn:)
      end

      def drawable(text)
        embedded = @font && EmbeddedFont.new(@font)
        text.each_char.map { drawable_character?(_1, embedded) ? _1 : "?" }.join
      end

      def drawable_character?(character, embedded)
        form_text(character, embedded)
        true
      rescue Prawn::Errors::IncompatibleStringEncoding
        false
      end

      def string(text)
        field_text(text)
      end
    end

    def initialize(values, flatten:, font: nil)
      super()
      raise ArgumentError, "values is #{values.inspect}: give a Hash of field names and values" unless values.is_a?(Hash)

      @values = values.transform_keys(&:to_s)
      @flatten = flatten
      @font = font
    end

    private

    # Filled in an embedded font, the form keeps what the source claims and asks of viewers: its XMP metadata, where
    # PDF/A and PDF/UA are declared, the output intents and the file identifier PDF/A asks for, and its viewer
    # preferences. In Helvetica, which is not embedded, those claims would be false, as they would be for flattened
    # values, drawn outside the structure tree: the filled PDF goes without them, as a combined one. So it does when
    # the copy cannot keep them true (claims_kept?). The information dictionary comes along, which the XMP mirrors.
    def copy_source(pdf:, **)
      version = super
      return version unless @font && !@flatten && claims_kept?

      @kept_catalog = @reader.catalog.slice(:Metadata, :OutputIntents, :ViewerPreferences).transform_values { @copier.copy(_1) }
      # PDF/A reads the metadata stream unfiltered, as Gamba writes its own.
      @kept_catalog[:Metadata].uncompressed = true if @kept_catalog[:Metadata].respond_to?(:uncompressed=)
      info = @reader.resolve(@reader.trailer[:Info])
      @kept_info = info.transform_values { @copier.copy(_1) } if info.is_a?(Hash)
      @copier.finish
      version
    end

    # The source's claims hold in the filled copy unless its structure did not come over whole, it carries files
    # (Factur-X's invoice), which the copy leaves out, or its metadata may claim a PDF/A part the copy does not write
    # (PDF/A-1 forbids its object streams, PDF/A-4 its information dictionary), colours its output intent does not
    # cover, a PDF/UA part but 1, the one whose structure the copy writes (PDF/UA-2's namespaces are left out), or
    # another standard (PDF/X, PDF/E, PDF/VT), which the redrawn fields do not check against.
    def claims_kept?
      catalog = @reader.catalog
      names = @reader.resolve(catalog[:Names])
      return false if @whole_structure == false || catalog.key?(:AF) || (names.is_a?(Hash) && names.key?(:EmbeddedFiles))

      info = @reader.resolve(@reader.trailer[:Info])
      return false if info.is_a?(Hash) && info.keys.any? { _1.to_s.match?(OTHER_STANDARDS) }

      metadata_claims_kept?(catalog)
    end

    # No metadata, or metadata read claiming PDF/UA-1 at most, and no PDF/A part or only 2 or 3 over an RGB output
    # intent, under whatever prefix; metadata that cannot be read (too long, in a filter the reader does not decode,
    # not UTF-8, not XML), or naming a namespace whose part it does not say plainly, may claim another.
    def metadata_claims_kept?(catalog)
      metadata = @reader.resolve(catalog[:Metadata])
      return true if metadata.nil?
      return false unless metadata.is_a?(PDF::Core::Reader::Stream) && metadata.data.bytesize <= MAX_XMP_BYTES

      xml = @reader.decoded(metadata)
      return false if xml.bytesize > MAX_XMP_BYTES || xml.include?("\0".b) || xml.b.match?(OTHER_STANDARDS)

      parts = identification_parts(xml)
      return false unless parts

      ua = parts.fetch(PDF_UA_IDENTIFICATION, [])
      pdf_a = parts.fetch(PDF_A_IDENTIFICATION, [])
      return false if ua.any? { _1 != "1" } || (ua.empty? && xml.b.include?("/pdfua/ns/id/"))
      return !xml.b.include?("/pdfa/ns/id/") if pdf_a.empty?

      pdf_a.all? { %w[2 3].include?(_1) } && rgb_output_intent?(catalog)
    rescue PDF::Core::Reader::LimitExceeded
      raise
    rescue Prawn::Errors::MalformedPDF
      false
    end

    # The parts the packet's identification schemas claim, by namespace, as elements or attributes named part, their
    # text stripped; nil for a packet that is no plain XML (a doctype, a parse error, deeper than an XMP packet nests).
    def identification_parts(xml)
      document = REXML::Document.new(xml.dup.force_encoding(Encoding::UTF_8))
      return nil if document.doctype || !document.root

      parts = Hash.new { |hash, namespace| hash[namespace] = [] }
      pending = [[document.root, 0]]
      until pending.empty?
        element, depth = pending.pop
        return nil if depth > MAX_XMP_DEPTH

        parts[element.namespace] << element.text.to_s.strip if element.name == "part"
        element.attributes.each_attribute { parts[_1.namespace] << _1.value.strip if _1.name == "part" }
        element.elements.each { pending << [_1, depth + 1] }
      end
      parts
    rescue REXML::ParseException, EncodingError
      nil
    end

    # Whether PDF/A's output intents all print RGB, as the redrawn fields paint: their borders and selections in
    # DeviceRGB, their text in DeviceGray, which PDF/A takes only over an output intent (ISO 19005-2 §6.2.4.3).
    def rgb_output_intent?(catalog)
      intents = Array(@reader.resolve(catalog[:OutputIntents])).filter_map { @reader.resolve(_1).then { |intent| intent if intent.is_a?(Hash) && intent[:S] == PDF_A_INTENT } }
      !intents.empty? && intents.all? do |intent|
        profile = @reader.resolve(intent[:DestOutputProfile])
        profile.is_a?(PDF::Core::Reader::Stream) && @reader.decoded(profile).byteslice(16, 4) == "RGB "
      end
    end

    def identified?
      !@kept_catalog.nil?
    end

    def finish_info(info)
      info.data.replace(@kept_info) if @kept_info
    end

    # A filled form makes no PDF/UA claim of its own: in an embedded font, it keeps the source's metadata, and its
    # claim with it; in Helvetica, it claims nothing. whole is false when a tagged source's structure did not come
    # over whole.
    def note_pdf_ua(_reader, whole, _bookmarks)
      @whole_structure = whole
    end

    def finish_catalog(root)
      root.data.merge!(@kept_catalog) if @kept_catalog
      @page_copies = @kids
      form = value_of(root.data[:AcroForm])
      # A field with no default appearance of its own, or from its parents, takes the form's (ISO 32000-1 §12.7.3.3).
      fields = form.is_a?(Hash) ? terminal_fields(form[:Fields], "", form.slice(:DA), 0) : {}
      unknown = @values.keys - fields.keys
      raise ArgumentError, "this PDF has no field #{unknown.map(&:inspect).join(", ")}: its fields are #{fields.keys.inspect}" unless unknown.empty?

      taken = form_font_dictionary(form)&.keys || []
      @appearances = Appearances.new(font: @font, taken:) { |data, stream| reference(data).tap { _1.stream = stream if stream } }
      @values.each { |name, value| fill(fields.fetch(name), value) }
      @appearances.finish
      unless @flatten
        merge_form_fonts(form)
        drop_unnamed_typing_fonts(form) if @font
      end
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
        own = inherited.merge(dictionary.slice(:FT, :Ff, :DA, :Opt, :MaxLen).transform_values { value_of(_1) })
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
      max_length = value_of(field[:MaxLen])
      valid_length = max_length.is_a?(Integer) && max_length.positive?
      Forms.check_text(text, comb: false, max_length:) if valid_length
      password = flags.anybits?(Forms::PASSWORD)
      # A password is drawn as asterisks and never stored (ISO 32000-1 §12.7.4.3, Table 228), as text_field does.
      if password
        field[:dictionary].delete(:V)
      else
        field[:dictionary][:V] = @appearances.string(text)
      end
      shown = password ? "*" * text.length : text
      # A malformed MaxLen gives no usable cell count.
      cells = max_length if flags.anybits?(Forms::COMB) && valid_length
      each_widget(field) do |widget, width, height, size|
        widget[:AP] = {N: @appearances.text(shown, width, height, size, multiline: flags.anybits?(Forms::MULTILINE), cells:)}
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
      # An option can pair an export value with the label the reader sees. Keep accepting labels.
      exports = []
      labels = Array(value_of(field[:Opt])).map do |entry|
        option = value_of(entry)
        if option.is_a?(Array)
          label = decode_leniently(value_of(option.last).to_s)
          exports << ((option.size == 2) ? decode_leniently(value_of(option.first).to_s) : label)
        else
          label = decode_leniently(option.to_s)
          exports << label
        end
        label
      end
      requested = value.to_s
      index = labels.index(requested) || exports.index(requested)
      raise ArgumentError, "#{value.inspect} is none of the options, #{labels.inspect}" unless index

      # Two labels can export the same value. Keep the row we chose, not the first row exporting it.
      field[:dictionary][:V] = @appearances.string(exports[index])
      field[:dictionary][:I] = [index] if field[:dictionary].key?(:I) || exports.count(exports[index]) > 1
      combo = field[:Ff].to_i.anybits?(Forms::COMBO)
      each_widget(field) do |widget, width, height, size|
        appearance = if combo
          @appearances.text(labels[index], width, height, size, multiline: false, cells: nil)
        else
          @appearances.list(labels, index, width, height, size)
        end
        widget[:AP] = {N: appearance}
      end
    end

    # Each widget, its size and font size; drawn in an embedded font, the widget's default appearance names it, and so
    # does its field's where it has its own. A flattened form keeps no field to type in.
    def each_widget(field)
      dictionary = field[:dictionary]
      typed_in = @appearances.font && !@flatten
      if typed_in && dictionary.key?(:DA) && !field[:widgets].any? { _1.equal?(dictionary) }
        dictionary[:DA] = embedded_default_appearance(field, dictionary)
      end
      field[:widgets].each do |widget|
        left, bottom, right, top = rectangle(widget)
        size = font_size(field, widget)
        widget[:DA] = embedded_default_appearance(field, widget) if typed_in
        yield widget, (right - left).abs, (top - bottom).abs, size
      end
    end

    # The default appearance the field had, its font the embedded one: its size, 0 for one that fits the box, and
    # its colour stay for what readers type. One with no font to replace, or too long to read, is written anew.
    def embedded_default_appearance(field, holder)
      setting = @appearances.setting(font_size(field, holder))
      appearance = (value_of(holder[:DA]) || field[:DA]).to_s.b
      return setting if appearance.bytesize > MAX_DEFAULT_APPEARANCE_BYTES

      appearance = appearance.gsub(/%[^\r\n]*/, " ")
      font = nil
      appearance.scan(%r{/[^\0\t\n\f\r /()<>\[\]{}%]+(?=[\0\t\n\f\r ]+[-+.\d]+[\0\t\n\f\r ]+Tf(?![^\0\t\n\f\r ()<>\[\]{}/%]))}) { font = Regexp.last_match }
      return setting unless font

      PDF::Core::LiteralString.new(appearance.dup.tap { _1[font.begin(0)...font.end(0)] = setting.to_s[%r{\A/\S+}] })
    end

    # The fonts of the form's resources, nil when a crafted file gives none, or not as dictionaries. create: makes
    # them where missing.
    def form_font_dictionary(form, create: false)
      return unless form.is_a?(Hash)

      resources = value_of(form[:DR])
      return unless resources.is_a?(Hash) || create

      form[:DR] = resources = {} unless resources.is_a?(Hash)
      fonts = value_of(resources[:Font])
      return fonts if fonts.is_a?(Hash)

      resources[:Font] = {} if create
    end

    # A form filled again in an embedded font names the new fill's typing font: the one an earlier fill wrote, which
    # no default appearance names any longer, leaves the form's resources, and the file with them.
    def drop_unnamed_typing_fonts(form)
      fonts = form_font_dictionary(form)
      return unless fonts

      named = typing_fonts_named(form)
      fonts.delete_if { |name, _font| name.to_s.match?(TYPING_FONT_NAME) && !named.include?(name.to_s) }
    end

    # The typing fonts the default appearances of the form, and of every field and widget under it, name: each
    # dictionary read once however a crafted file links them, each appearance scanned once.
    def typing_fonts_named(form)
      seen = {}.compare_by_identity
      named = Set.new
      queue = [form, *value_of(form[:Fields])]
      while (node = queue.shift)
        node = value_of(node)
        next unless node.is_a?(Hash) && !seen.key?(node)

        seen[node] = true
        value_of(node[:DA]).to_s.b.scan(TYPING_FONT_TOKEN) { named << Regexp.last_match(1) }
        queue.concat(Array(value_of(node[:Kids]))) unless node.equal?(form)
      end
      named
    end

    # The form's resources name the fonts the filled fields' default appearances point to.
    def merge_form_fonts(form)
      fonts = @appearances.form_fonts_used
      form_font_dictionary(form, create: true)&.merge!(fonts) unless fonts.empty?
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
        resources = value_of(page.data[:Resources]).dup || {}
        xobjects = (value_of(resources[:XObject]) || {}).dup
        index = 0
        widgets.each do |widget|
          dictionary = value_of(widget)
          next if dictionary[:F].to_i.anybits?(HIDDEN)

          form = appearance(dictionary)
          next unless form

          index += 1 while xobjects.key?(:"Flat#{index}")
          name = :"Flat#{index}"
          index += 1
          xobjects[name] = form
          drawing << "q\n#{PDF::Core.real_params(placement(form, rectangle(dictionary)))} cm\n/#{name} Do\nQ\n"
        end
        others.empty? ? page.data.delete(:Annots) : page.data[:Annots] = others
        resources[:XObject] = xobjects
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
