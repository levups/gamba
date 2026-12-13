# frozen_string_literal: true

module Gamba
  module Prawn
    module Errors
      PdfUaViolation = Class.new(StandardError)
    end
  end
end

module Gamba
  # Tagged PDF (ISO 32000-1 §14.7 and §14.8), switched on with pdf: :ua (PDF/UA-1, ISO 14289-1) or pdf_a: :a
  # (PDF/A-3a): a structure tree that says what the content is and in which order it reads, each piece of content
  # drawn in a marked-content sequence naming its element, and what only decorates the page marked as an artifact.
  # Content drawn outside both raises: a reader would never see it.
  module Tagging
    # A node of the structure tree: a standard structure type (P, H1, Table…), its attributes (Alt, Lang, A), and
    # its kids, other elements or the marked-content sequences that hold its content, as [page, MCID].
    class Element
      NO_ATTRIBUTES = {}.freeze

      attr_reader :type, :attributes, :kids

      def initialize(type, parent, attributes = NO_ATTRIBUTES)
        @type = type
        @attributes = attributes
        @kids = []
        parent&.kids&.push(self)
      end

      # A figure is read as one: its alternative text, not what it is drawn with.
      def whole?
        @type == :Figure
      end

      # The table row of this table element at a row index of Prawn's table, made when its first cell is drawn.
      def row(index)
        (@rows ||= {})[index] ||= Element.new(:TR, self)
      end
    end

    # The words of a link and the annotations that open it (ISO 14289-1 §7.18.5): a link wrapped over several lines
    # is one element, each line's words and annotation in it. Its text describes each annotation, as /Contents.
    class Link < Element
      attr_reader :target, :words

      def initialize(parent, target)
        super(:Link, parent)
        @target = target
        @words = []
      end

      def text
        @words.join(" ").split.join(" ")
      end
    end

    # An annotation in the element of the link it opens, an OBJR kid of that element.
    Annotation = Struct.new(:reference, :page)

    # A marked-content sequence: around an element's content, or an artifact when element is nil. page is the page
    # it is open on, nil once a page break closed it there: it opens again on the next page, when something is drawn.
    Mark = Struct.new(:element, :properties, :page)

    # Operators starting what paints the page: a text object, a path, an image, a shading (ISO 32000-1 §8.2). A
    # marked-content sequence goes around them, never inside a text or a path object.
    BEGINS_GRAPHICS_OBJECT = /(?:\A|\s)(?:BT|BI|Do|m|re|sh)$/
    DOCUMENT_TYPE = :Document
    # A BCP 47 language tag, as /Lang takes it: fr, en-GB, zh-Hant-TW.
    LANGUAGE_TAG = /\A[A-Za-z]{1,8}(?:-[A-Za-z0-9]{1,8})*\z/
    HEADING_LEVELS = {H1: 1, H2: 2, H3: 3, H4: 4, H5: 5, H6: 6}.freeze
    # Something besides spaces and invisible format characters (zero-width space, byte order mark…).
    VISIBLE = /[^[:space:]\p{Cf}]/

    # Text a reader sees or hears: a title, an alt. A string in another encoding counts if it converts to UTF-8.
    def self.visible_text?(value)
      value.is_a?(String) && value.valid_encoding? && value.encode(Encoding::UTF_8).match?(VISIBLE)
    rescue EncodingError
      false
    end

    # Binary bytes that are UTF-8, as File.binread returns them, read as the text they hold; anything else as given.
    def self.text(value)
      return value unless value.is_a?(String) && value.encoding == Encoding::BINARY

      utf8 = value.dup.force_encoding(Encoding::UTF_8)
      utf8.valid_encoding? ? utf8 : value
    end

    def tagged?
      !@tagging.nil?
    end

    def pdf_ua?
      @pdf_ua == true
    end

    # An element of the structure tree under the current one, which the block's elements and content go into.
    # Nothing is made untagged, or within an artifact. A block left by an error before drawing anything, a box that
    # cannot fit and is rescued, leaves no empty element behind, nor a heading level the next heading must follow.
    def tag_structure(type, **attributes, &)
      return yield unless tagging_structure? && !@tagging.last.whole?

      attributes.compact!
      check_text_attributes(type, attributes)
      check_list_nesting(type)
      heading_level = @heading_level
      check_heading_level(type) if pdf_ua?

      parent = @tagging.last
      element = Tagging::Element.new(type, parent, attributes)
      within_element(element, &).tap { element = nil }
    ensure
      if element&.kids&.empty?
        parent.kids.delete(element)
        @heading_level = heading_level
      end
    end

    # A cell of the table element being drawn, in the row element of its row index: a header cell for the :Column
    # or the :Row its scope says, or a data cell. In a figure, the cell is part of it; outside a table element,
    # nothing is made.
    def tag_table_cell(row, scope:, colspan:, rowspan:, &)
      return yield unless tagging_structure?
      return tag_content(&) if @tagging.last.whole?
      return yield unless (table = @tagging.last).type == :Table

      attributes = Tagging::Element::NO_ATTRIBUTES
      if scope || colspan > 1 || rowspan > 1
        table_attributes = {O: :Table}
        table_attributes[:Scope] = scope if scope
        table_attributes[:ColSpan] = colspan if colspan > 1
        table_attributes[:RowSpan] = rowspan if rowspan > 1
        attributes = {A: table_attributes}
      end
      cell = Tagging::Element.new(scope ? :TH : :TD, table.row(row), attributes)
      within_element(cell) { within_mark(Tagging::Mark.new(cell), &) }
    end

    # What the block draws is the content of the current element.
    def tag_content(&)
      return yield unless tagging_structure?

      check_list_nesting(nil)
      within_mark(Tagging::Mark.new(@tagging.last), &)
    end

    # What the block draws is the label of the list item being drawn, its bullet or its number: an Lbl element of
    # the item, beside the body that holds the rest of its content (ISO 32000-1 §14.8.4.3.3).
    def tag_list_label(**attributes, &)
      return yield unless tagging_structure? && !@tagging.last.whole?

      body = @tagging[-1]
      item = @tagging[-2]
      unless body.type == :LBody && item&.type == :LI
        raise tagging_violation, "#{tagging_standard} reads a list label as the label of its list item: give role: :list_label to a " \
          "text directly in a box of role: :list_item"
      end

      label = Tagging::Element.new(:Lbl, nil, attributes.compact)
      item.kids.insert(item.kids.index(body), label)
      within_element(label, &)
    ensure
      item.kids.delete(label) if label&.kids&.empty?
    end

    # What the block draws only decorates the page, as a header or a footer of type :Pagination and subtype
    # :Header or :Footer: readers skip it. Elements and content within it are neither made nor marked.
    def tag_artifact(type = nil, subtype = nil, &)
      return yield unless tagged?

      properties = type && "<</Type /#{type}#{" /Subtype /#{subtype}" if subtype}>>"
      within_mark(Tagging::Mark.new(nil, properties), &)
    end

    # What only decorates a part of the content, a table cell's background or border: an artifact, unless it is
    # drawn within tagged content, a table nested in a cell, where an artifact cannot be (ISO 14289-1 §7.1).
    def tag_decoration(&)
      return yield if tagged? && @marks.any?(&:element)

      tag_artifact(&)
    end

    # What the block draws, the words of a link to target, is the content of a Link element under the current
    # element, the one drawn just before when it opens the same target: a link wrapped over several lines. The
    # current element's sequences close around it, a marked-content sequence holding no other with an MCID, and
    # open again with what is drawn after it.
    def tag_link(target, words, &)
      return yield unless tagged?

      unless tagging_structure? && !@tagging.last.whole?
        raise tagging_violation, "#{tagging_standard} reads each link with the content, and this one is in an " \
          "artifact or a figure: draw it in a box of the content, or leave the link out (#{words.strip.inspect})"
      end

      link = continued_link(target) || Tagging::Link.new(@tagging.last, target)
      link.words << words
      close_marks_on_page
      outer_marks = @marks
      @marks = []
      within_element(link) { within_mark(Tagging::Mark.new(link), &) }
    ensure
      @marks = outer_marks if outer_marks
    end

    # An annotation goes in the Link element whose words are being drawn: no other can be tagged yet.
    def tag_annotation(options)
      return yield unless tagged?

      link = @marks.last&.element
      unless options[:Subtype] == :Link && link.is_a?(Tagging::Link)
        raise tagging_violation, "#{tagging_standard} tags the links of a text's words, and no other annotation " \
          "yet: give a span a link, or leave the annotation out"
      end

      structure_annotation(link, yield, page)
    end

    # A form field's widget annotation, the block's, in a Form element of its own under the current element: what a
    # reader fills in is read where it stands among the content (ISO 14289-1 §7.18.4). description names the field.
    def tag_widget(description)
      return yield unless tagged?

      unless tagging_structure? && !@tagging.last.whole?
        raise tagging_violation, "#{tagging_standard} reads each form field with the content, and #{description} is in an " \
          "artifact or a figure: place it in a box of the content"
      end
      if @running_repeaters
        raise tagging_violation, "#{tagging_standard} reads each form field once, where it stands among the content, and " \
          "#{description} is drawn again on each page by a repeater: place it in a box of the content"
      end

      check_list_nesting(:Form)
      reference = yield
      structure_annotation(Tagging::Element.new(:Form, @tagging.last), reference, page)
    end

    private

    # The annotation, an OBJR kid of its Link or Form element, mapped back to it by the parent tree.
    def structure_annotation(element, reference, page)
      element.kids << Tagging::Annotation.new(reference, page)
      (@tagged_annotations ||= []) << [reference, element, page]
      reference
    end

    def continued_link(target)
      last = @tagging.last.kids.last
      last if last.is_a?(Tagging::Link) && last.target == target
    end

    def initialize_tagging(options)
      pdf = options.delete(:pdf)
      raise ArgumentError, "pdf is #{pdf.inspect}: :ua is the only conformance level, PDF/UA-1" unless [nil, false, :ua].include?(pdf)

      @pdf_ua = pdf == :ua
      return unless @pdf_ua || @pdf_a_conformance == "A"

      check_tagging_options(options)
      # The open elements, the document's own first, then the marks open on the page, the innermost last.
      @tagging = [Tagging::Element.new(DOCUMENT_TYPE, nil)]
      @marks = []
      # By page, the element of each marked-content sequence, at its MCID.
      @elements_by_page = {}.compare_by_identity
    end

    def check_tagging_options(options)
      lang = options[:lang]
      if lang && !(lang.is_a?(String) && lang.match?(Tagging::LANGUAGE_TAG))
        raise ArgumentError, "lang is #{lang.inspect}: give a language tag, \"fr\" or \"en-GB\""
      end
      return unless @pdf_ua

      unless lang
        raise Prawn::Errors::PdfUaViolation, 'PDF/UA documents say their language, for screen readers to speak it: lang: "en"'
      end
      title = options.dig(:info, :Title)
      return if Tagging.visible_text?(title)

      raise Prawn::Errors::PdfUaViolation, "PDF/UA documents have a title, shown in the window bar: info: {Title: \"…\"}, not #{title.inspect}"
    end

    def tagging_structure?
      tagged? && @marks.none? { _1.element.nil? }
    end

    # Boxes check their alt and lang when made (Gamba::Layout::Node): here a figure must have an alt.
    def check_text_attributes(type, attributes)
      alt = attributes[:Alt]
      if type == :Figure && !Tagging.visible_text?(alt)
        raise tagging_violation, "#{tagging_standard} gives every figure an alternative text: alt: \"…\", not #{alt.inspect}"
      end
    end

    # A list holds list items only, and a list item sits in a list. type is nil for content marked in the current
    # element.
    def check_list_nesting(type)
      parent = @tagging.last.type
      return unless (type == :LI) ? parent != :L : (parent == :L && type != :LI)

      raise tagging_violation, (type == :LI) ? "#{tagging_standard} puts a list item in a list: role: :list on its container" :
        "#{tagging_standard} puts only list items in a list: role: :list_item on each of its boxes"
    end

    # PDF/UA reads headings as an outline: the first is an h1, and each goes at most one level below the last.
    def check_heading_level(type)
      level = HEADING_LEVELS[type]
      return unless level

      last = @heading_level || 0
      if level > last + 1
        raise Prawn::Errors::PdfUaViolation, "PDF/UA does not skip heading levels: an h#{level} " \
          "#{last.zero? ? "comes first, before any h1" : "follows an h#{last}"}"
      end
      @heading_level = level
    end

    def tagging_standard
      pdf_ua? ? "PDF/UA" : "PDF/A-3a"
    end

    def tagging_violation
      pdf_ua? ? Prawn::Errors::PdfUaViolation : Prawn::Errors::PdfAViolation
    end

    def within_element(element)
      @tagging << element
      yield
    ensure
      @tagging.pop
    end

    # The sequence is written when something is drawn in it: a box that moves to the next page before drawing
    # leaves no empty sequence behind, and its decoration sees nothing drawn on the page it leaves.
    def within_mark(mark)
      @marks << mark
      begin
        yield
      ensure
        @marks.pop
        add_content("EMC") if mark.page
      end
    end

    def write_mark(mark)
      mark.page = page
      if mark.element
        elements = (@elements_by_page[page] ||= [])
        mark.element.kids << [page, elements.size]
        add_content("/#{mark.element.type} <</MCID #{elements.size}>> BDC")
        elements << mark.element
      else
        add_content(mark.properties ? "/Artifact #{mark.properties} BDC" : "/Artifact BMC")
      end
    end

    # Called before the content goes to the page: what paints opens the sequences not written on this page yet, or
    # raises when it is in none. Within an artifact, only the outermost one is: what it holds is part of it, and
    # the elements around it wait for content of their own.
    def check_tagged_content(string)
      innermost = @marks.last
      return if innermost&.page || !string.match?(Tagging::BEGINS_GRAPHICS_OBJECT)

      unless innermost
        raise tagging_violation, "#{tagging_standard} tags all content, and this is drawn outside any tagged box or artifact: " \
          "draw it with Gamba's boxes, or leave it out (#{string.strip.lines.last.strip.inspect})"
      end

      artifact = @marks.index { _1.element.nil? }
      if artifact
        # Artifacts within one, a decoration moved beneath what it holds, are written too: they leave it.
        @marks[artifact..].each { |mark| write_mark(mark) unless mark.element || mark.page }
      else
        @marks.each { |mark| write_mark(mark) unless mark.page }
      end
    end

    # Before leaving a page, the sequences open on it are closed there.
    def close_marks_on_page
      @marks&.reverse_each do |mark|
        next unless mark.page

        add_content("EMC")
        mark.page = nil
      end
    end

    # The structure tree, the parent tree that maps each page's marked content back to its elements, and the
    # catalog entries a tagged PDF and PDF/UA ask for. A document rendered again rewrites the same objects. Content
    # on a deleted page is left out: its page is no longer written.
    def finalize_tagging
      raise ArgumentError, "a marked-content sequence is still open" unless @marks.empty?

      # PDF/UA-1 is PDF 1.7, whatever version an imported page came from.
      pdf_ua? ? @version = 1.7 : min_version(1.7)
      references = (@structure_references ||= {}.compare_by_identity)
      kept_pages = pages.to_h { [_1, true] }.compare_by_identity
      tree = (@structure_tree ||= ref!({}))
      tree.data.replace(Type: :StructTreeRoot, K: [structure_reference(@tagging.first, tree, references, kept_pages)])
      nums = []
      pages.each do |page|
        elements = @elements_by_page[page]
        next unless elements

        page.dictionary.data[:StructParents] = nums.size / 2
        nums << (nums.size / 2) << elements.map { references.fetch(_1) }
      end
      finalize_annotations(nums, references, kept_pages)
      tree.data[:ParentTree] = (@parent_tree ||= ref!({})).tap { _1.data.replace(Nums: nums) }
      tree.data[:ParentTreeNextKey] = nums.size / 2
      @root.data[:StructTreeRoot] = tree
      @root.data[:MarkInfo] = {Marked: true}
      @root.data[:ViewerPreferences] = {**(@root.data[:ViewerPreferences] || {}), DisplayDocTitle: true}
    end

    # Each annotation maps back to its Link or Form element, after the pages in the parent tree; a link is described
    # by its words, a widget by its field's tooltip. A page with annotations orders them as its structure does
    # (ISO 14289-1 §7.18.3).
    def finalize_annotations(nums, references, kept_pages)
      @tagged_annotations&.each do |annotation, element, page|
        next unless kept_pages[page]

        annotation.data[:StructParent] = nums.size / 2
        if element.is_a?(Tagging::Link)
          annotation.data[:Contents] = element.text.empty? ? element.target : element.text
        end
        nums << (nums.size / 2) << references.fetch(element)
        page.dictionary.data[:Tabs] = :S
      end
    end

    def structure_reference(element, parent, references, kept_pages)
      reference = (references[element] ||= ref!({}))
      reference.data.replace(Type: :StructElem, S: element.type, P: parent, **element.attributes)
      reference.data[:K] = element.kids.filter_map do |kid|
        case kid
        # A Form element holds one widget, and goes with the page it is on (ISO 14289-1 §7.18.4).
        when Tagging::Element then structure_reference(kid, reference, references, kept_pages) unless kid.type == :Form && kid.kids.none? { kept_pages[_1.page] }
        when Tagging::Annotation then {Type: :OBJR, Obj: kid.reference, Pg: kid.page.dictionary} if kept_pages[kid.page]
        else
          page, mcid = kid
          {Type: :MCR, Pg: page.dictionary, MCID: mcid} if kept_pages[page]
        end
      end
      reference
    end
  end
end
