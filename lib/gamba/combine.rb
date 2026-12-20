# frozen_string_literal: true

require "rexml/document"

module Gamba
  # Each page keeps its resources and content streams as they were encoded; only the page dictionaries and the
  # document structure are written anew. Outlines, form fields and tagged structure are carried over, and links land
  # on the copies of their pages, named destinations included.
  class Combine
    include PageBoxes

    BOXES = %i[MediaBox CropBox BleedBox TrimBox ArtBox].freeze
    NOTHING_LISTED = [].freeze
    SOURCE_KEYS = %i[pdf pages rotate outline].freeze
    # What a structure element says of all its content (ISO 32000-1 table 323): title, alternate description,
    # replacement text, expansion of an abbreviation.
    REPLACEMENT_TEXT_KEYS = %i[T Alt ActualText E].freeze
    # The entry of each form action listing the fields it acts on (ISO 32000-1 tables 237, 238, 239).
    FIELD_ACTION_TARGETS = {"Hide" => :T, "SubmitForm" => :Fields, "ResetForm" => :Fields}.freeze
    # Outline items and name tree nodes followed, at most: real files hold far fewer, crafted ones loop.
    MAX_OUTLINE_ITEMS = 100_000
    MAX_NAME_TREE_DEPTH = 64
    GO_TO = PDF::Core::Name.new(value: "GoTo")
    XYZ = PDF::Core::Name.new(value: "XYZ")
    # A quarter turn counterclockwise, the way combine_pdf turns a page to the requested orientation.
    QUARTER_TURN = ROTATIONS.fetch(270)
    DUBLIN_CORE_NAMESPACE = "http://purl.org/dc/elements/1.1/"
    RDF_NAMESPACE = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    # XMP metadata read for a PDF/UA claim, at most: a real packet holds a few kilobytes, and REXML takes about 20 ms
    # to parse 64 KB of elements; a larger one claims nothing.
    MAX_XMP_BYTES = 64 * 1024
    # PDFDocEncoding (ISO 32000-1 Annex D) as UTF-8, byte by byte: Latin-1 but for the accents at 0x18-0x1F and the
    # punctuation at 0x80-0xA0. The bytes it leaves undefined (0x7F, 0x9F, 0xAD) keep their Latin-1 code points, so
    # that two names differing only there stay apart.
    PDF_DOC_ENCODING = Array.new(256) { _1.chr(Encoding::UTF_8) }.tap do |table|
      table[0x18, 8] = %w[˘ ˇ ˆ ˙ ˝ ˛ ˚ ˜]
      table[0x80, 33] = %W[• † ‡ … — – ƒ ⁄ ‹ › − ‰ „ “ ” ‘ ’ ‚ ™ ﬁ ﬂ Ł Œ Š Ÿ Ž ı ł œ š ž \u009F €]
    end.freeze

    # page_size: a name from PDF::Core::PageGeometry::SIZES or [width, height] in points; each page is scaled to fit
    # it, keeping its proportions, from the lower left corner. orientation: :portrait or :landscape; a page the other
    # way round turns a quarter. A page /Rotate is applied to its content first. With neither, pages are copied
    # untouched.
    def initialize(page_size: nil, orientation: nil)
      @orientation = orientation&.to_sym
      raise ArgumentError, "orientation must be :portrait or :landscape" unless [nil, :portrait, :landscape].include?(@orientation)

      @page_size = page_size_in_points(page_size)
    end

    # Each source is a PDF (bytes, or an IO), or a Hash: {pdf:, pages: 1..3 or [2, 5] (from 1, in the order given),
    # rotate: a quarter turn clockwise or more (90, 180, 270), outline: a title its bookmarks go under}.
    def call(sources)
      sources = sources.to_a
      @objects = []
      @kids = []
      @identifiers = {}
      @shared = {}
      @outline_items = []
      @form = nil
      @structure = nil
      @pdf_ua_title = nil
      @pages_found = false
      count_io_uses(sources)
      @pages_reference = reference({Type: :Pages})
      root = reference({Type: :Catalog, Pages: @pages_reference})
      info = reference({Producer: "Gamba"})
      version = sources.filter_map { copy_source(**source_options(_1)) }.max || 1.3
      if @kids.empty?
        raise Prawn::Errors::MalformedPDF, "This PDF has no pages" unless sources.empty? || @pages_found
        raise ArgumentError, "no pages to combine: a PDF needs one"
      end

      @pages_reference.data.merge!(Kids: @kids, Count: @kids.size)
      root.data[:Outlines] = outline_root(@outline_items) unless @outline_items.empty?
      root.data[:AcroForm] = form_dictionary if @form
      finish_structure(root) if @structure
      finish_pdf_ua(root, info) if @pdf_ua_title
      finish_catalog(root)
      finish_info(info)
      PDF::Core::Writer.call(objects: reachable_objects(root, info), root:, info:, version:, identified: identified?)
    ensure
      @io_uses = @bytes_by_io = nil
    end

    private

    # What a subclass adds to the catalog once the pages are copied.
    def finish_catalog(_root)
    end

    # What a subclass puts in the information dictionary instead of Gamba's: a filled form keeps its source's.
    def finish_info(_info)
    end

    # Whether the file gets an /ID in its trailer, which PDF/A asks for: one a subclass keeps PDF/A writes it.
    def identified?
      false
    end

    # The objects the catalog and the information dictionary lead to, numbered anew. What was copied for pages left
    # out (structure elements, annotations, fields and their values) or replaced since is not written: it would stay
    # readable in the file.
    def reachable_objects(*roots)
      reached = Set.new.compare_by_identity
      values = roots
      until values.empty?
        case (value = values.pop)
        when PDF::Core::Reference then values << value.data if reached.add?(value)
        when Hash then value.each_value { values << _1 }
        when Array then value.each { values << _1 }
        when PDF::Core::Serializable then values << value.to_hash
        end
      end
      @objects.select { reached.include?(_1) }.each.with_index(1) { |reference, identifier| reference.identifier = identifier }
    end

    def page_size_in_points(page_size)
      return nil if page_size.nil?

      width, height = page_size.is_a?(Array) ? page_size : PDF::Core::PageGeometry::SIZES.fetch(page_size.to_s.upcase) { raise ArgumentError, "Unknown page size #{page_size.inspect}" }
      # With an orientation, the size follows it, as Prawn's page_layout does; without, it is used as given.
      width, height = [width, height].minmax if @orientation
      width, height = height, width if @orientation == :landscape
      [width.to_f, height.to_f]
    end

    # How many times each IO is given: one given more than once is read once, and its bytes kept until its last use.
    def count_io_uses(sources)
      @io_uses = {}.compare_by_identity
      @bytes_by_io = {}.compare_by_identity
      sources.each do |source|
        pdf = source.is_a?(Hash) ? source[:pdf] : source
        @io_uses[pdf] = @io_uses.fetch(pdf, 0) + 1 if pdf.respond_to?(:read)
      end
    end

    # An IO is read from where the caller left it, and never again: a pipe cannot be read twice.
    def source_bytes(source)
      return source.to_s unless source.respond_to?(:read)

      bytes = @bytes_by_io.delete(source) || source.read
      @bytes_by_io[source] = bytes if (@io_uses[source] -= 1).positive?
      bytes
    end

    def source_options(source)
      return {pdf: source} unless source.is_a?(Hash)

      unknown = source.keys - SOURCE_KEYS
      raise ArgumentError, "Unknown source options #{unknown.map(&:inspect).join(", ")}: #{SOURCE_KEYS.join(", ")}" unless unknown.empty?
      raise ArgumentError, "a source Hash takes its PDF as pdf:" unless source.key?(:pdf)

      rotate = source.fetch(:rotate, 0)
      raise ArgumentError, "rotate is #{rotate.inspect}: give a multiple of 90" unless rotate.is_a?(Integer) && (rotate % 90).zero?
      if source.key?(:outline) && !(source[:outline].is_a?(String) && !source[:outline].empty?)
        raise ArgumentError, "outline is #{source[:outline].inspect}: give a title"
      end

      source
    end

    # The source's version, or nil when it gives no page: the version follows what is copied.
    def copy_source(pdf:, pages: nil, rotate: 0, outline: nil)
      reader = PDF::Core::Reader.new(source_bytes(pdf))
      all_pages = reader.pages
      @pages_found ||= !all_pages.empty?
      numbers = page_numbers(pages, all_pages.size)
      selected = numbers.map { all_pages[_1 - 1] }
      copies = copy_pages(reader, selected, all_pages, rotate % 360)
      return if copies.empty?

      bookmarks = copy_outline(reader, outline, copies.first)
      copy_form(reader, copies)
      # A page selection prunes and reorders the structure, which can break what PDF/UA asks of tables, lists and
      # headings: only a source given whole, each page once and in order, keeps its claim.
      whole = copy_structure(reader, copies) && numbers == (1..all_pages.size).to_a
      note_pdf_ua(reader, whole, bookmarks)
      reader.version
    end

    # The source's structure tree under one root shared by all sources, its elements in order after the earlier
    # sources'; each copied page and annotation gets a new key in the parent tree, and what sits on pages left out goes.
    # Whether the structure came over whole: every element kept, every parent tree key reached from a page or annotation
    # copied (a form XObject's would point nowhere), no element IDs, with an ID tree or without, or attribute classes,
    # which are not merged, and no unnumbered headings, which PDF/UA forbids mixing with numbered ones or repeating under
    # one root. nil for an untagged source.
    def copy_structure(reader, copies)
      tree_reference = reader.catalog[:StructTreeRoot]
      tree = reader.resolve(tree_reference)
      return unless tree.is_a?(Hash)

      @structure ||= {root: reference({}), kids: [], nums: [], owners: {}, role_map: {}, lang: reader.resolve(reader.catalog[:Lang])}
      @copier.place(tree_reference.number, @structure[:root]) if tree_reference.is_a?(PDF::Core::Reader::Ref)
      parents = number_tree(reader.resolve(tree[:ParentTree]), {}, 0)
      # An annotation listed on several pages, or copied once for a page taken twice, is renumbered once.
      renumbered = Set.new.compare_by_identity
      first_entry = @structure[:nums].size
      used = copies.flat_map do |page|
        repair_marked_content(page.data, parents)
        annotations = Array(value_of(page.data[:Annots])).map { value_of(_1) }.grep(Hash).select { renumbered.add?(_1) }
        [renumber_parent(page.data, :StructParents, parents), *annotations.map { renumber_parent(_1, :StructParent, parents) }]
      end
      # The root's kids: an array, or a single element, which ISO 32000-1 §14.7.2 allows too.
      top = reader.resolve(tree[:K])
      top = [tree[:K]] if top.is_a?(Hash)
      kids = Array(top).filter_map { @copier.copy(_1) }
      role_map = reader.resolve(tree[:RoleMap])
      role_map = role_map.is_a?(Hash) ? @copier.copy(role_map) : {}
      @copier.finish
      renames = merge_role_map(role_map)
      @pruned = false
      kept = kids.select { prune_structure(_1, 0).first }
      kept.each { rename_roles(_1, renames, 0) } unless renames.empty?
      keep_language(kept, reader.resolve(reader.catalog[:Lang]))
      @structure[:kids].concat(kept)
      elements = structure_elements(kept, {}.compare_by_identity, 0)
      forget_pruned_parents(first_entry, elements)
      types = {}
      !@pruned && kept.size == kids.size && !kept.empty? && (parents.keys - used).empty? && !tree.key?(:IDTree) &&
        !tree.key?(:ClassMap) && elements.each_key.none? { _1.key?(:ID) || standard_type(_1[:S], types) == :H }
    end

    # Damage to a Flate stream can leave just the ID of /MCID, which readers take for inline image data.
    # The parent tree gives the tag at each MCID. Keep a reconstruction only if the original checksum agrees.
    def repair_marked_content(page, parents)
      return unless (entries = @reader.resolve(parents[page[:StructParents]])).is_a?(Array)

      # Resizing wraps the original streams between two more for the transformation.
      Array(value_of(page[:Contents])).each { |content| repair_content_stream(content, entries) }
    end

    def repair_content_stream(content, entries)
      return unless content.is_a?(PDF::Core::Reference) && content.stream? && content.data.is_a?(Hash)
      return unless content.data[:Filter] == PDF::Core::Reader::FLATE && !content.data[:DecodeParms]

      bytes = content.stream
      return unless (data = damaged_content(bytes))

      repaired = data.gsub(%r{/[A-Za-z0-9]+[ \r\n]+ID (\d{1,9})>> BDC}n) do |fragment|
        index = Regexp.last_match(1)
        element = @reader.resolve(entries[index.to_i])
        tag = element[:S] if element.is_a?(Hash)
        next fragment unless tag.is_a?(PDF::Core::Name) && tag.value.bytesize <= 127

        "#{PDF::Core.escape_name(tag.value)} <</MCID #{index}>> BDC"
      end
      return if repaired == data || Zlib.adler32(repaired) != bytes.unpack1("N", offset: bytes.bytesize - 4)

      content.stream = Zlib::Deflate.deflate(repaired)
    end

    # Try only small streams: stop at the first full output buffer, or when inflation succeeds.
    def damaged_content(bytes)
      return unless bytes.bytesize.between?(6, 16_384)

      inflater = Zlib::Inflate.new
      inflater.inflate(bytes) { return }
      nil
    rescue Zlib::Error => error
      inflater.flush_next_out if error.is_a?(Zlib::DataError) && inflater.total_in == bytes.bytesize
    ensure
      inflater&.reset
      inflater&.close
    end

    # A parent tree entry of the source naming an element pruned names nothing instead, so that the element is not
    # written: an annotation's goes, with the annotation's key, and an MCID keeps its place in its page's array, direct
    # or indirect.
    def forget_pruned_parents(first_entry, elements)
      nums = @structure[:nums]
      (first_entry + 1).step(nums.size - 1, 2) do |index|
        parent = nums[index]
        entries = value_of(parent)
        if !entries.is_a?(Array)
          forget_parent(index) unless elements.key?(entries)
        elsif parent.is_a?(PDF::Core::Reference)
          parent.data = entries.map { _1 if elements.key?(value_of(_1)) }
        else
          nums[index] = entries.map { _1 if elements.key?(value_of(_1)) }
        end
      end
    end

    # The parent tree's keys and values, but for the keys whose entry went.
    def parent_tree_numbers
      @structure[:nums].each_slice(2).flat_map { |key, parent| parent.nil? ? [] : [key, parent] }
    end

    # The parent tree entry at an index of the numbers goes, and the key of the annotation it was for: its key is not
    # given to another, so that the next key stays past every key written.
    def forget_parent(index)
      @structure[:nums][index] = nil
      @structure[:owners][@structure[:nums][index - 1]]&.delete(:StructParent)
    end

    # The source's role map joins the document's. A custom type an earlier source maps to another role is renamed
    # Note_2, Note_3…, so each source's elements keep their own role: the renames, by name.
    def merge_role_map(role_map)
      merged = @structure[:role_map]
      renames = role_map.each_with_object({}) do |(name, role), found|
        next unless merged.key?(name) && merged[name] != role

        found[name] = (2..).lazy.map { :"#{name}_#{_1}" }.find { !merged.key?(_1) && !role_map.key?(_1) }
      end
      role_map.each do |name, role|
        role = PDF::Core::Name.new(value: renames[role.value.to_sym].to_s) if role.is_a?(PDF::Core::Name) && renames.key?(role.value.to_sym)
        merged[renames.fetch(name, name)] ||= role
      end
      renames
    end

    # The structure types of an element and of those beneath it, renamed.
    def rename_roles(element, renames, depth)
      data = value_of(element)
      return unless data.is_a?(Hash) && depth < MAX_NAME_TREE_DEPTH && !content_reference?(data)

      type = data[:S]
      data[:S] = PDF::Core::Name.new(value: renames[type.value.to_sym].to_s) if type.is_a?(PDF::Core::Name) && renames.key?(type.value.to_sym)
      Array(data[:K]).each { rename_roles(_1, renames, depth + 1) }
    end

    # A source in another language than the document's keeps it on its top elements that name none: they inherited
    # the catalog's, which the document's replaces.
    def keep_language(kids, lang)
      return if lang.nil? || lang == @structure[:lang]

      kids.each { |kid| value_of(kid)[:Lang] ||= lang if value_of(kid).is_a?(Hash) }
    end

    # Each key of a number tree (ISO 32000-1 §7.9.7) with its value, as the source holds them.
    def number_tree(node, values, depth)
      return values unless node.is_a?(Hash) && depth < MAX_NAME_TREE_DEPTH

      Array(@reader.resolve(node[:Nums])).each_slice(2) { |key, value| values[key] = value if key.is_a?(Integer) }
      Array(@reader.resolve(node[:Kids])).each { number_tree(@reader.resolve(_1), values, depth + 1) }
      values
    end

    # The source's key, given a new one.
    def renumber_parent(dictionary, key, parents)
      old = dictionary[key]
      return unless old.is_a?(Integer)

      new = @structure[:nums].size / 2
      dictionary[key] = new
      @structure[:owners][new] = dictionary
      @structure[:nums] << new << (parents.key?(old) ? @copier.copy(parents[old]) : [])
      old
    end

    # Whether an element keeps content on the pages copied: its marked content and objects on pages left out go, then
    # the elements left empty. An element on a page left out, its own or else its parent's, keeps what it holds on pages
    # kept; one that loses content loses the text standing for all of it too. A page the source names as null is its
    # parent's.
    # Returns whether it keeps anything, and whether it lost content of a page left out, beneath it too.
    def prune_structure(element, depth, parent_left_out = false)
      data = value_of(element)
      return [false, false] unless data.is_a?(Hash) && depth < MAX_NAME_TREE_DEPTH

      left_out = data[:Pg].nil? ? parent_left_out || @copier.led_nowhere?(data, :Pg) : false
      # An array of kids, inline or indirect, or a single kid.
      kids = value_of(data[:K])
      kids = [data[:K]] unless kids.is_a?(Array)
      lost = false
      kept = kids.select do |kid|
        keep, lost_beneath = prune_kid(kid, depth, left_out)
        lost ||= lost_beneath
        keep
      end
      # An empty table cell goes too, so a source that loses anything loses its PDF/UA claim.
      @pruned ||= kept.size < kids.size
      if lost
        REPLACEMENT_TEXT_KEYS.each { data.delete(_1) }
        data[:A] = without_summary(data[:A]) if data.key?(:A)
      end
      data.delete(:Pg) if data[:Pg].nil?
      data[:K] = kept
      [!kept.empty?, lost]
    end

    # An element's attributes, a dictionary or an array of them and their revision numbers, without the summary of a
    # table (ISO 32000-1 table 349), which tells of all its rows. Copied rather than changed: the copier writes
    # attributes the same as another element's once, for both. An array is looked into one level only: it lists
    # dictionaries, never arrays, and one listing itself would loop.
    def without_summary(attributes)
      value = value_of(attributes)
      return dictionary_without_summary(attributes) unless value.is_a?(Array)

      trimmed = value.map { dictionary_without_summary(_1) }
      (trimmed.zip(value).all? { _1.equal?(_2) }) ? attributes : trimmed
    end

    def dictionary_without_summary(attributes)
      value = value_of(attributes)
      (value.is_a?(Hash) && value.key?(:Summary)) ? value.except(:Summary) : attributes
    end

    # An element's kid as prune_structure answers for an element: whether it stays, and whether content of a page left
    # out went with it.
    def prune_kid(kid, depth, left_out)
      case (content = value_of(kid))
      when Integer then [!left_out, left_out]
      when Hash
        return prune_structure(kid, depth + 1, left_out) unless content_reference?(content)

        keep = kept_content?(content, left_out)
        [keep, !keep]
      else [false, false]
      end
    end

    # Whether a marked-content or object reference sits on a page kept, its own or else its element's; one to an
    # annotation left out leads nowhere. A null the source wrote is no link to anything left out: it stands as the key
    # left out would.
    def kept_content?(reference, element_left_out)
      return false if @copier.led_nowhere?(reference, :Obj)
      return !element_left_out if reference[:Pg].nil? && !@copier.led_nowhere?(reference, :Pg)

      !reference[:Pg].nil?
    end

    # A marked-content or object reference, as opposed to an element.
    def content_reference?(dictionary)
      type = dictionary[:Type]
      %w[MCR OBJR].include?(type.respond_to?(:value) ? type.value : type.to_s)
    end

    def finish_structure(root)
      structure = @structure
      tree = structure[:root]
      structure[:parent_tree] = reference({Nums: parent_tree_numbers})
      tree.data = {Type: :StructTreeRoot, K: structure[:kids], ParentTree: structure[:parent_tree], ParentTreeNextKey: structure[:nums].size / 2}
      tree.data[:RoleMap] = structure[:role_map] unless structure[:role_map].empty?
      root.data[:StructTreeRoot] = tree
      root.data[:MarkInfo] = {Marked: true}
      root.data[:Lang] = structure[:lang] if structure[:lang]
    end

    # The dictionaries of elements and of those beneath them, once pruned, as keys; each walked once, however many
    # parents list it.
    def structure_elements(elements, found, depth)
      return found unless depth < MAX_NAME_TREE_DEPTH

      elements.each do |element|
        data = value_of(element)
        next unless data.is_a?(Hash) && !content_reference?(data) && !found.key?(data)

        found[data] = true
        structure_elements(data[:K], found, depth + 1) if data[:K].is_a?(Array)
      end
      found
    end

    # A structure type as a Symbol, a custom one read through the role map as the standard type it stands for. types
    # holds each name's, so that a long chain of roles is walked once whatever the elements naming its roles. On a
    # cycle each role stands for the one before it, as a walk from it finds, whichever role the first walk started at.
    def standard_type(type, types)
      path = {}
      found = cycle = nil
      while type.is_a?(PDF::Core::Name) || type.is_a?(Symbol)
        name = type.is_a?(Symbol) ? type : type.value.to_sym
        if types.key?(name)
          found = types[name]
          break
        end
        if path.key?(name)
          cycle = name
          break
        end

        path[name] = true
        found = name
        type = @structure[:role_map][name]
      end
      path.each_key { types[_1] = found }
      if cycle
        names = path.keys
        names[names.index(cycle)..].each_cons(2) { |before, role| types[role] = before }
      end
      found
    end

    # PDF/UA-1 when every source giving pages is tagged, its structure carried over whole, its language in its catalog,
    # and says so: the merged file then says so too, titled as its first source. A language given on elements only
    # would leave the merged catalog, its title or later outlines without one. Bookmarks name no language of their own,
    # so a source bringing some must be in the first one's. Once a source does not claim, the metadata of those after
    # it goes unread.
    def note_pdf_ua(reader, whole_structure, bookmarks)
      return if @pdf_ua_title == false

      lang = reader.resolve(reader.catalog[:Lang])
      tag = decode_leniently(lang).strip if lang.is_a?(String)
      title = pdf_ua_title(reader) if whole_structure && tag && !tag.empty? &&
        (!bookmarks || tag.casecmp?(decode_leniently(@structure[:lang].to_s).strip))
      @pdf_ua_title = title ? (@pdf_ua_title || title) : false
    end

    # The title of a source whose XMP metadata declares PDF/UA-1, from its information dictionary or else from its
    # XMP dc:title; nil for any other source. Metadata that does not decode, parse or expand claims nothing: REXML
    # raises a RuntimeError when entities expand too far.
    def pdf_ua_title(reader)
      descriptions = pdf_ua_descriptions(reader)
      usable_title(info_title(reader)) || usable_title(xmp_title(descriptions)) if descriptions
    rescue PDF::Core::Reader::LimitExceeded
      raise
    rescue Prawn::Errors::MalformedPDF, REXML::ParseException, RuntimeError
      nil
    end

    # The source's information dictionary /Title as UTF-8; nil when it has none, or one that does not decode.
    def info_title(reader)
      info = reader.resolve(reader.trailer[:Info])
      title = info.is_a?(Hash) && reader.resolve(info[:Title])
      decode(title) if title.is_a?(String)
    rescue PDF::Core::Reader::LimitExceeded
      raise
    rescue Prawn::Errors::MalformedPDF, EncodingError
      nil
    end

    def usable_title(text)
      text if text&.valid_encoding? && !text.strip.empty? && !text.match?(PdfA::XML_FORBIDDEN_CHARACTERS)
    end

    # The rdf:Description elements of the source's XMP metadata, when one declares PDF/UA-1: pdfuaid:part, in its
    # namespace, as a property of the document itself, an element or an attribute of a top-level description. A
    # packet past MAX_XMP_BYTES, or with a document type declaration, which XMP never needs and an entity bomb does,
    # claims nothing.
    def pdf_ua_descriptions(reader)
      metadata = reader.resolve(reader.catalog[:Metadata])
      # A stream longer than MAX_XMP_BYTES would decode to more: it claims nothing, left undecoded.
      return unless metadata.is_a?(PDF::Core::Reader::Stream) && metadata.data.bytesize <= MAX_XMP_BYTES

      # Most packets name no PDF/UA namespace and need no parsing; those that do are checked by namespace below.
      xml = reader.decoded(metadata)
      return if xml.bytesize > MAX_XMP_BYTES || !xml.include?("/pdfua/ns/id/")

      document = REXML::Document.new(xml.dup.force_encoding(Encoding::UTF_8))
      return if document.doctype || !document.root

      rdf = [document.root, *document.root.elements].find { rdf?(_1, "RDF") }
      descriptions = rdf ? rdf.elements.select { rdf?(_1, "Description") } : []
      # XMP Part 1 §7.4: every description of a packet names the same resource, the document; one naming another
      # describes something else.
      return if descriptions.uniq { _1.attribute("about", RDF_NAMESPACE)&.value.to_s }.size > 1

      descriptions if descriptions.any? do |description|
        description.attributes.each_attribute.any? { pdf_ua_part?(_1, _1.value) } ||
          description.elements.any? { pdf_ua_part?(_1, _1.text) }
      end
    end

    def rdf?(element, name)
      element.name == name && element.namespace == RDF_NAMESPACE
    end

    def pdf_ua_part?(node, value)
      node.name == "part" && node.namespace == PdfA::PDFUA_NAMESPACE && value.to_s.strip == "1"
    end

    # The XMP dc:title, its x-default alternative first.
    def xmp_title(descriptions)
      title = descriptions.flat_map { _1.elements.to_a }.find { _1.name == "title" && _1.namespace == DUBLIN_CORE_NAMESPACE }
      return unless title

      items = title.elements.flat_map { _1.elements.to_a }.select { rdf?(_1, "li") }
      (items.find { _1.attributes["xml:lang"] == "x-default" } || items.first)&.text
    end

    # What PDF/UA-1 asks of the catalog beyond the structure: the title shown, and XMP metadata naming the part.
    def finish_pdf_ua(root, info)
      info.data[:Title] = @pdf_ua_title
      root.data[:ViewerPreferences] = {DisplayDocTitle: true}
      metadata = reference({Type: :Metadata, Subtype: :XML})
      metadata.stream = <<~XMP.b
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
        <rdf:RDF xmlns:rdf="#{RDF_NAMESPACE}">
        <rdf:Description rdf:about="" xmlns:pdfuaid="#{PdfA::PDFUA_NAMESPACE}" xmlns:dc="#{DUBLIN_CORE_NAMESPACE}" xmlns:pdf="http://ns.adobe.com/pdf/1.3/">
        <pdfuaid:part>1</pdfuaid:part>
        <dc:title><rdf:Alt><rdf:li xml:lang="x-default">#{@pdf_ua_title.encode(xml: :text)}</rdf:li></rdf:Alt></dc:title>
        <pdf:Producer>Gamba</pdf:Producer>
        </rdf:Description>
        </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
      XMP
      metadata.uncompressed = true
      root.data[:Metadata] = metadata
    end

    # A PDF text string as UTF-8: UTF-16 or, since PDF 2.0, UTF-8 with its byte order mark, PDFDocEncoding otherwise.
    # Raises EncodingError when its UTF-16 or UTF-8 does not decode.
    def decode(text)
      bytes = text.b
      return bytes.byteslice(2..).force_encoding(Encoding::UTF_16BE).encode(Encoding::UTF_8) if bytes.start_with?("\xFE\xFF".b)
      return pdf_doc_encoded(bytes) unless bytes.start_with?("\xEF\xBB\xBF".b)

      utf8 = bytes.byteslice(3..).force_encoding(Encoding::UTF_8)
      raise Encoding::InvalidByteSequenceError, "A text string with a UTF-8 byte order mark is not UTF-8" unless utf8.valid_encoding?

      utf8
    end

    def pdf_doc_encoded(bytes)
      bytes.each_byte.map { PDF_DOC_ENCODING[_1] }.join
    end

    # A field name or option whose UTF-16 or UTF-8 does not decode is read byte by byte, so that two such stay apart.
    def decode_leniently(text)
      decode(text)
    rescue EncodingError
      pdf_doc_encoded(text.b)
    end

    # The source's fields whose widgets sit on the pages copied, after those of the sources before it; a top-level
    # field named like an earlier one is renamed name_2, name_3…, so that both keep their values.
    def copy_form(reader, copies)
      form = reader.resolve(reader.catalog[:AcroForm])
      return unless form.is_a?(Hash)

      fields = Array(reader.resolve(form[:Fields])).filter_map { @copier.copy(_1) if _1.is_a?(PDF::Core::Reader::Ref) }
      resources = @copier.copy(form[:DR])
      @copier.finish
      kept = copies.flat_map { Array(value_of(_1.data[:Annots])) }.to_h { [_1, true] }.compare_by_identity
      source_appearance = reader.resolve(form[:DA])
      source_appearance = nil unless source_appearance.is_a?(String)
      if @form
        renamed = merge_resources(resources)
        appearance = source_appearance unless source_appearance == @form[:appearance] && renamed.empty?
      else
        @form = {fields: [], names: {}, resources:, appearance: source_appearance, need_appearances: false}
        renamed = {}
      end
      @form[:need_appearances] ||= form[:NeedAppearances] == true
      fields.each do |field|
        next unless keep_field?(field, kept, 0)

        adopt_appearance(field, appearance, renamed, 0) if appearance || !renamed.empty?
        rename_field(field)
        @form[:fields] << field
      end
    end

    # A later source's form resources added to the combined form's: a font named like another of an earlier source
    # takes a name of its own, returned by its old one, which its fields' default appearances are rewritten to.
    def merge_resources(resources)
      source = value_of(resources)
      return {} unless source.is_a?(Hash)

      target = value_of(@form[:resources])
      unless target.is_a?(Hash)
        @form[:resources] = resources
        return {}
      end

      source.each { |key, value| target[key] = value unless key == :Font || target.key?(key) }
      fonts = value_of(source[:Font])
      return {} unless fonts.is_a?(Hash)

      combined = value_of(target[:Font])
      unless combined.is_a?(Hash)
        target[:Font] = source[:Font]
        return {}
      end

      fonts.each_with_object({}) do |(name, font), renamed|
        existing = combined[name]
        next combined[name] = font if existing.nil?
        next if existing.equal?(font) || existing == font

        index = 1
        index += 1 while combined.key?(:"#{name}_#{index}") || fonts.key?(:"#{name}_#{index}")
        combined[:"#{name}_#{index}"] = font
        renamed[name.to_s.b] = "#{name}_#{index}"
      end
    end

    # A field's default appearances, its own and its widgets', naming the fonts renamed by their new names; one that
    # leans on its source form's default appearance takes it, when the combined form's differs.
    def adopt_appearance(field, appearance, renamed, depth)
      data = value_of(field)
      return unless data.is_a?(Hash) && depth < MAX_NAME_TREE_DEPTH

      own = value_of(data[:DA])
      own = (appearance if depth.zero?) unless own.is_a?(String)
      data[:DA] = PDF::Core::ByteString.new(own.to_s.b.gsub(%r{/([^\s/\[\]()<>{}%]+)(?=\s+[-+]?[\d.]+\s+Tf)}n) { renamed_font(Regexp.last_match(0), renamed) }) if own
      Array(value_of(data[:Kids])).each { adopt_appearance(_1, nil, renamed, depth + 1) }
    end

    # A font operand of a default appearance, by its new name when merge_resources renamed it: compared as it reads,
    # its #xx escapes decoded, and written escaped.
    def renamed_font(operand, renamed)
      name = operand.byteslice(1..).gsub(/#(\h\h)/n) { Regexp.last_match(1).hex.chr }
      renamed.key?(name) ? PDF::Core.escape_name(renamed[name]) : operand
    end

    # A field stays if one of its widgets does, its other kids going, and its triggers' actions as
    # acting_on_fields_kept leaves them.
    def keep_field?(field, kept, depth)
      data = value_of(field)
      return false unless data.is_a?(Hash) && depth < MAX_NAME_TREE_DEPTH

      kids = Array(value_of(data[:Kids]))
      return kept.key?(field) if kids.empty?

      data[:Kids] = kids.select { keep_field?(_1, kept, depth + 1) }
      return false if data[:Kids].empty?

      keep_trigger_actions(data)
      true
    end

    # Names compare as they read, whatever their encoding; a new one is written in PDFDocEncoding when it reads back
    # the same, in UTF-16 otherwise.
    def rename_field(field)
      data = value_of(field)
      name = decode_leniently(data[:T].to_s)
      candidate = name
      index = 1
      candidate = "#{name}_#{index += 1}" while @form[:names].key?(candidate)
      @form[:names][candidate] = true
      bytes = (pdf_doc_encoded(candidate.b) == candidate) ? candidate : PDF::Core.utf16be(candidate)
      data[:T] = PDF::Core::ByteString.new(bytes) unless candidate == name
    end

    def form_dictionary
      reference({Fields: @form[:fields], DR: @form[:resources], DA: @form[:appearance], NeedAppearances: @form[:need_appearances] || nil}.compact)
    end

    # A copied value: a reference's data, or the value itself.
    def value_of(value)
      (value.is_a?(PDF::Core::Reference) && !value.stream?) ? value.data : value
    end

    def page_numbers(pages, count)
      return (1..count).to_a if pages.nil?

      numbers = case pages
      when Integer then [pages]
      when Range then range_numbers(pages, count)
      when Array then pages
      else raise ArgumentError, "pages is #{pages.inspect}: give a Range, an Array or an Integer, from 1"
      end
      outside = numbers.reject { _1.is_a?(Integer) && _1.between?(1, count) }
      raise ArgumentError, "pages #{outside.inspect}: this PDF has pages 1 to #{count}" unless outside.empty?

      numbers
    end

    # A range is checked by its ends before it is listed: one without an end, or reaching far past the file, would be
    # listed forever or at length. What it lists is checked page by page after.
    def range_numbers(range, count)
      first, last = range.begin, range.end
      listable = first.is_a?(Integer) && last.is_a?(Numeric) && last.finite? && (first > last || (first >= 0 && last <= count + 1))
      raise ArgumentError, "pages #{range.inspect}: this PDF has pages 1 to #{count}" unless listable

      range.to_a
    end

    def reference(data)
      PDF::Core::Reference.new(@objects.size + 1, data).tap { @objects << _1 }
    end

    # Page references first, so a link from one page to another lands on the copy instead of dragging the old tree;
    # one to a page left out leads nowhere. A page taken twice is linked to as its first copy.
    def copy_pages(reader, selected, all_pages, rotate)
      @reader = reader
      @copier = Copier.new(reader, shared: @shared, identifiers: @identifiers) { reference(_1) }
      @actions_walked = {}.compare_by_identity
      @actions_left = {}.compare_by_identity
      @actions_shared = {}.compare_by_identity
      @actions_answered = {}.compare_by_identity
      @triggers_kept = {}.compare_by_identity
      all_pages.each { |source_reference, _page| @copier.leave_out(source_reference.number) if source_reference.is_a?(PDF::Core::Reader::Ref) }
      leave_out_annotations(selected, all_pages)
      placed = {}
      pages = selected.map do |source_reference, page|
        copy = reference(nil)
        if source_reference.is_a?(PDF::Core::Reader::Ref) && !placed[source_reference.number]
          placed[source_reference.number] = true
          @copier.place(source_reference.number, copy)
        end
        page = page.merge(Rotate: (rotation(page) + rotate) % 360) unless rotate.zero?
        [copy, page]
      end
      @matrix_by_page = nil
      @moved_destinations = nil
      annotations_to_move = []
      pages.each do |copy, page|
        matrix, *sizes = transformation(page)
        # A page of a damaged page tree may carry page tree keys: they and what they lead to are left out.
        copy.data = @copier.copy(matrix ? page.except(:Parent, :B, :Kids, :Count, *BOXES, :Rotate, :Contents) : page.except(:Parent, :B, :Kids, :Count))
        # An explicit size is in points, even when the source's box already has those numbers in other units.
        copy.data.delete(:UserUnit) if @page_size
        copy.data[:Type] = :Page
        copy.data[:Parent] = @pages_reference
        # A page names its resources even when it has none (ISO 32000-1 §7.7.3.3): qpdf 12.4 repairs a page without.
        copy.data[:Resources] ||= {}
        if matrix
          (@matrix_by_page ||= {}.compare_by_identity)[copy] = matrix
          reshape(copy.data, page, matrix, *sizes)
          annotations_to_move << [copy.data[:Annots], matrix] if copy.data[:Annots]
        end
        @kids << copy
      end
      @copier.finish
      resolve_named_link_destinations(pages.map(&:first))
      @copier.finish
      moved = {}.compare_by_identity
      annotations_to_move.each { |annotations, matrix| move_annotations(annotations, matrix, moved) }
      pages.map(&:first)
    end

    # The annotations of pages left out, and the fields whose widgets all sit on pages left out, are left out too: an
    # action, a structure element or a popup of what is kept that names one leads nowhere, instead of writing it. A
    # field with no widget on any page sits on none left out, and one a widget kept names as its parent, or its
    # parent's, stays. What a page lists among its annotations that is none, without a rectangle, is not left out. A
    # source leaving no annotation out leaves its actions as they are. Telling what is an annotation parses it: one is
    # enough to know actions are walked, and the copier tells the others only when a link reaches them.
    def leave_out_annotations(selected, all_pages)
      kept = annotation_numbers(selected)
      left = annotation_numbers(all_pages).reject { |number, _| kept.key?(number) }
      @leaving_out = left.any? { |number, _| Copier.annotation?(@reader.object(number)) }
      return unless @leaving_out

      left.each_key { @copier.leave_out_annotation(_1) }
      keep_widgets_parents(kept)
      form = @reader.resolve(@reader.catalog[:AcroForm])
      visited = {}
      listed(form[:Fields]).each { leave_out_unless_kept(_1, kept, left, 0, visited) } if form.is_a?(Hash)
    end

    # The fields above the widgets kept, added to them: a field stays when one of its widgets does, whether or not
    # its kids list it.
    def keep_widgets_parents(kept)
      kept.keys.each do |number|
        object = @reader.object(number)
        subtype = object.is_a?(Hash) && object[:Subtype]
        next unless (subtype.respond_to?(:value) ? subtype.value : subtype.to_s) == "Widget"

        MAX_NAME_TREE_DEPTH.times do
          parent = object[:Parent]
          break unless parent.is_a?(PDF::Core::Reader::Ref) && !kept.key?(parent.number)

          kept[parent.number] = true
          object = @reader.resolve(parent)
          break unless object.is_a?(Hash)
        end
      end
    end

    # An /Annots array the pages share is walked once.
    def annotation_numbers(pages)
      walked = {}
      pages.each_with_object({}) do |(_reference, page), numbers|
        annotations = page[:Annots]
        next if annotations.is_a?(PDF::Core::Reader::Ref) && walked.key?(annotations.number)

        walked[annotations.number] = true if annotations.is_a?(PDF::Core::Reader::Ref)
        listed(annotations).each { numbers[_1.number] = true if _1.is_a?(PDF::Core::Reader::Ref) }
      end
    end

    # What an array of the source lists, or the one entry given without an array.
    def listed(value)
      entries = @reader.resolve(value)
      return entries if entries.is_a?(Array)

      value.nil? ? NOTHING_LISTED : [value]
    end

    # Leaves out a field whose widgets, itself or among its kids, all sit on pages left out: whether it stays, nil for
    # a kid that is no field (null, or of another kind), which has no say. A field out of reach, inline or too deep,
    # stays. Each field is walked once, however many parents list it.
    def leave_out_unless_kept(reference, kept, left, depth, visited)
      return true if depth >= MAX_NAME_TREE_DEPTH
      return reference.is_a?(Hash) || nil unless reference.is_a?(PDF::Core::Reader::Ref)
      return visited[reference.number] if visited.key?(reference.number)

      visited[reference.number] = false
      field = @reader.resolve(reference)
      return visited[reference.number] = nil unless field.is_a?(Hash)

      answers = listed(field[:Kids]).map { leave_out_unless_kept(_1, kept, left, depth + 1, visited) }
      answers.compact!
      found = answers.any? || kept.key?(reference.number) || (answers.empty? && !(left.key?(reference.number) && Copier.annotation?(field)))
      @copier.leave_out(reference.number) unless found
      visited[reference.number] = found
    end

    # Links naming a destination of their file point to it explicitly: names would clash between files.
    def resolve_named_link_destinations(copies)
      copies.each do |copy|
        annotations = copy.data[:Annots]
        annotations = annotations.data if annotations.is_a?(PDF::Core::Reference)
        Array(annotations).each do |annotation|
          dictionary = annotation.is_a?(PDF::Core::Reference) ? annotation.data : annotation
          next unless dictionary.is_a?(Hash)

          if dictionary.key?(:Dest)
            dictionary[:Dest] = link_destination(dictionary[:Dest])
          elsif (action = value_of(dictionary[:A])).is_a?(Hash) && action[:S] == GO_TO
            # Identical indirect actions can be shared by files in which the same name means different pages.
            target = value_of(action[:D])
            if named?(target)
              dictionary[:A] = action.merge(D: copied_destination(target))
            else
              move_destination(target)
            end
          end
          if dictionary.key?(:A)
            action = acting_on_fields_kept(dictionary[:A])
            action ? dictionary[:A] = action : dictionary.delete(:A)
          end
          keep_trigger_actions(dictionary)
          keep_parents_trigger_actions(dictionary)
        end
        keep_trigger_actions(copy.data)
      end
    end

    # The triggers of a widget's fields, up its parents: a field reached only from its widget is not in the form's
    # tree. A parent answered already has had its own parents answered too.
    def keep_parents_trigger_actions(dictionary)
      MAX_NAME_TREE_DEPTH.times do
        dictionary = value_of(dictionary[:Parent])
        break unless dictionary.is_a?(Hash) && keep_trigger_actions(dictionary)
      end
    end

    # The actions of an annotation's, a page's or a field's triggers as acting_on_fields_kept leaves them, each
    # dictionary once; triggers left with no action go. Whether it was answered only now.
    def keep_trigger_actions(dictionary)
      return false if @triggers_kept.key?(dictionary)

      @triggers_kept[dictionary] = true
      triggers = value_of(dictionary[:AA])
      return true unless triggers.is_a?(Hash) && !triggers.empty?

      triggers.transform_values! { acting_on_fields_kept(_1) }.compact!
      dictionary.delete(:AA) if triggers.empty?
      true
    end

    # A form action without the fields of pages left out, its targets, and the actions chained after it likewise. One
    # that named only those goes, as a reset or a submission naming no field acts on every field (ISO 32000-1
    # §12.7.5.2, §12.7.5.3): the actions chained after it take its place, nil without any. One that named none already,
    # or acts on every field but those named (the Include/Exclude flag, bit 1), stays.
    # Each action of the source is answered once, however many annotations, triggers and bookmarks share it, and an
    # action taking another's place is one object they all share.
    def acting_on_fields_kept(action)
      dictionary = value_of(action)
      return action unless @leaving_out && dictionary.is_a?(Hash)

      @actions_left.fetch(dictionary) { @actions_left[dictionary] = action_left(action) }
    end

    def action_left(action)
      first, *rest = actions_kept(action)
      return first if first.nil? || (rest.empty? && (first.equal?(action) || first.is_a?(PDF::Core::Reference)))

      # Run depth first (§12.6.2): what followed the first action runs before the actions that came after it.
      dictionary = value_of(first)
      reference(rest.empty? ? dictionary : dictionary.merge(Next: [*chained_actions(dictionary), *rest]))
    end

    # An action as acting_on_fields_kept leaves it, followed by its chain: the actions that take its place when it goes,
    # none when nothing of it is left. Each action of the source is answered and walked once, however many actions
    # chain to it. A chain looping back to an action while it is walked keeps that link when both actions stay, and is
    # cut there when either goes, so that what takes the place of one that goes is never copied from a chain not walked
    # yet. The walk keeps its own stack, so that a chain of any length is walked whole. Only a source leaving
    # annotations out walks them.
    def actions_kept(action)
      dictionary = value_of(action)
      return [action] unless dictionary.is_a?(Hash)
      return @actions_walked[dictionary] || [] if @actions_walked.key?(dictionary)

      @actions_walked[dictionary] = nil
      # Each frame: the action, its dictionary, its chain, how far the chain is walked, what of it is kept.
      stack = [[action, dictionary, chained_actions(dictionary), 0, []]]
      until stack.empty?
        frame = stack.last
        chain = frame[2]
        if frame[3] < chain.size
          following = chain[frame[3]]
          frame[3] += 1
          walked = value_of(following)
          if @actions_walked.key?(walked)
            frame[4].concat(@actions_walked[walked] || looping_back(following, walked, frame[1]))
          else
            @actions_walked[walked] = nil
            stack << [following, walked, chained_actions(walked), 0, []]
          end
        else
          stack.pop
          answer = action_answered(frame[0], frame[1], frame[4])
          stack.last[4].concat(answer) unless stack.empty?
        end
      end
      @actions_walked[dictionary]
    end

    # A link back to an action still walked, from an action whose chain is walked: kept when both stay. Only a reference
    # can loop back.
    def looping_back(following, walked, dictionary)
      kept = following.is_a?(PDF::Core::Reference) && action_kept?(walked) && action_kept?(dictionary)
      kept ? [following] : []
    end

    # An action once its chain is walked, its /Next left with what of it is kept: itself, or what takes its place.
    def action_answered(action, dictionary, kept)
      following = next_entries(dictionary)
      if kept.empty? && !following.empty?
        dictionary.delete(:Next)
      elsif kept.size != following.size || kept.zip(following).any? { !_1.equal?(_2) }
        dictionary[:Next] = (kept.size == 1) ? kept.first : kept
      end
      @actions_walked[dictionary] = action_kept?(dictionary) ? [action] : replacing_actions(dictionary)
    end

    # Whether an action still acts on fields, answered once: the answer drops the targets left out.
    def action_kept?(dictionary)
      @actions_answered.fetch(dictionary) { @actions_answered[dictionary] = acts_on_fields_kept?(dictionary) }
    end

    # The actions chained after one that goes, once its chain is walked, as one object however many chains it takes the
    # place in: written inline, or as a list, actions chaining twice over to each other would double the file, or the
    # lists, at each level. Two actions or more take its place as the first followed by the others.
    def replacing_actions(dictionary)
      first, *rest = chained_actions(dictionary)
      return [] unless first
      return [shared_action(first)] if rest.empty?

      [reference(value_of(first).merge(Next: [*chained_actions(value_of(first)), *rest]))]
    end

    def shared_action(action)
      return action if action.is_a?(PDF::Core::Reference)

      @actions_shared.fetch(action) { @actions_shared[action] = reference(action) }
    end

    # The actions chained after an action: what /Next names that is an action, nothing left out or of another kind.
    def chained_actions(dictionary)
      next_entries(dictionary).select { value_of(_1).is_a?(Hash) }
    end

    # What /Next names: one entry, or an array of them.
    def next_entries(dictionary)
      following = value_of(dictionary[:Next])
      following.is_a?(Array) ? following : [dictionary[:Next]].compact
    end

    # Whether a form action still acts on fields once those of pages left out go from its targets.
    def acts_on_fields_kept?(dictionary)
      type = dictionary[:S]
      key = FIELD_ACTION_TARGETS[type.respond_to?(:value) ? type.value : type.to_s]
      return true unless key && dictionary.key?(key)

      # Only targets linking to a field left out go: a null the source wrote names none, as the key left out would.
      targets = dictionary[key]
      targets = targets.data if targets.is_a?(PDF::Core::Reference) && targets.data.is_a?(Array)
      if targets.is_a?(Array)
        kept = targets.reject.with_index { |_, index| @copier.led_nowhere?(targets, index) }
        return true if kept.size == targets.size
      else
        return true unless @copier.led_nowhere?(dictionary, key)

        kept = []
      end
      flags = value_of(dictionary[:Flags])
      return false if kept.compact.empty? && !(key == :Fields && flags.is_a?(Integer) && flags.odd?)

      dictionary[key] = kept
      true
    end

    def link_destination(destination)
      resolved = value_of(destination)
      return copied_destination(resolved) if named?(resolved)

      move_destination(resolved)
      destination
    end

    # Links and bookmarks can share one XYZ array. Its position follows the target page, even when the
    # page carrying the link stayed put. A null coordinate keeps the viewer's position on that axis.
    def move_destination(destination, source = nil)
      return unless @matrix_by_page && destination.is_a?(Array) && destination.size == 5 && destination[1] == XYZ
      return unless (matrix = @matrix_by_page[destination.first])

      @moved_destinations ||= Set.new.compare_by_identity
      return unless @moved_destinations.add?(destination)

      # A freshly copied bookmark can still have pending references. Read its coordinates from the source.
      x = source ? number(source[2]) : numeric(value_of(destination[2]))
      y = source ? number(source[3]) : numeric(value_of(destination[3]))
      a, b, c, d, e, f = matrix
      destination[2] = a.zero? ? y && c * y + e : x && a * x + e
      destination[3] = d.zero? ? x && b * x + f : y && d * y + f
    end

    def named?(destination)
      destination.is_a?(PDF::Core::ByteString) || destination.is_a?(String) || destination.is_a?(PDF::Core::Name)
    end

    # A destination of the source, explicit, as an array whose page is the copy: nil when it names nothing or
    # points to a page left out.
    def copied_destination(destination)
      destination = named_destination(destination) if named?(destination)
      destination = @reader.resolve(destination)
      destination = @reader.resolve(destination[:D]) if destination.is_a?(Hash)
      return nil unless destination.is_a?(Array) && !destination.empty?

      copied = @copier.copy(destination)
      move_destination(copied, destination)
      copied.first.nil? ? nil : copied
    end

    def named_destination(name)
      catalog = @reader.catalog
      if name.is_a?(PDF::Core::Name)
        dests = @reader.resolve(catalog[:Dests])
        return dests.is_a?(Hash) ? dests[name.value.to_sym] : nil
      end

      names = @reader.resolve(catalog[:Names])
      names.is_a?(Hash) ? name_tree_value(@reader.resolve(names[:Dests]), name.b, 0, {}) : nil
    end

    def name_tree_value(node, key, depth, visited)
      return nil unless node.is_a?(Hash) && depth < MAX_NAME_TREE_DEPTH

      pairs = @reader.resolve(node[:Names])
      if pairs.is_a?(Array)
        pairs.each_slice(2) { |name, value| return value if @reader.resolve(name).to_s.b == key }
      end
      Array(@reader.resolve(node[:Kids])).each do |kid|
        next if kid.is_a?(PDF::Core::Reader::Ref) && (visited[kid.number] || !(visited[kid.number] = true))

        value = name_tree_value(@reader.resolve(kid), key, depth + 1, visited)
        return value if value
      end
      nil
    end

    # The source's bookmarks, with their destinations on the copies, after those of the sources before it; under one
    # item titled outline, leading to the source's first page, when it is given. Each source walks its tree with a
    # budget of MAX_OUTLINE_ITEMS and visits each item once, however many times its file links to it. Whether the
    # source brought bookmarks of its own.
    def copy_outline(reader, title, first_page)
      outlines = reader.resolve(reader.catalog[:Outlines])
      @outline_count = 0
      @outline_visited = {}
      items = outlines.is_a?(Hash) ? outline_items(outlines[:First], 0) : []
      @copier.finish
      keep_field_actions(items)
      if title
        @outline_items << {Title: PDF::Core::ByteString.new(title.encode(Encoding::UTF_16BE).prepend("\uFEFF".encode(Encoding::UTF_16BE)).b), Dest: first_page && [first_page, :Fit], children: items}
      else
        @outline_items.concat(items)
      end
      !items.empty?
    end

    # Bookmarks' actions, once copied, as acting_on_fields_kept leaves them; a bookmark left leading nowhere goes,
    # unless it still holds others. One that never led anywhere, a title alone, stays.
    def keep_field_actions(items)
      items.each do |item|
        keep_field_actions(item[:children])
        item[:A] = acting_on_fields_kept(item[:A]) if item.key?(:A)
      end
      items.reject! { |item| (item.key?(:A) || item.key?(:Dest)) && !item[:A] && !item[:Dest] && item[:children].empty? }
    end

    # Each item of a level, siblings through Next, children through First, as {Title:, Dest: or A:, children:}.
    def outline_items(reference, depth)
      items = []
      while depth < MAX_NAME_TREE_DEPTH && (item = unvisited_outline_item(reference)) && (@outline_count += 1) <= MAX_OUTLINE_ITEMS
        title = @reader.resolve(item[:Title])
        entry = {Title: title.is_a?(String) ? title : PDF::Core::ByteString.new(""), children: outline_items(item[:First], depth + 1)}
        action = @reader.resolve(item[:A])
        if item[:Dest]
          entry[:Dest] = copied_destination(item[:Dest])
        elsif action.is_a?(Hash) && action[:S] == GO_TO
          entry[:Dest] = copied_destination(action[:D])
        elsif action
          entry[:A] = @copier.copy(item[:A])
        end
        # A bookmark to a page left out goes, unless it holds others.
        items << entry if entry[:Dest] || entry[:A] || !entry[:children].empty? || !(item[:Dest] || action)
        reference = item[:Next]
      end
      items
    end

    # The item a reference leads to, once by its number, or an item written in place: ISO 32000-1 §12.3.3 makes items
    # objects of their own, but one written in place cannot be reached twice, so it cannot loop.
    def unvisited_outline_item(reference)
      if reference.is_a?(PDF::Core::Reader::Ref)
        return if @outline_visited[reference.number]

        @outline_visited[reference.number] = true
        reference = @reader.resolve(reference)
      end
      reference if reference.is_a?(Hash)
    end

    # The outline tree of the items, each level linked both ways, closed below the top level.
    def outline_root(items)
      root = reference({Type: :Outlines})
      link_outline_items(root, items)
      root.data[:Count] = items.size
      root
    end

    def link_outline_items(parent, items)
      references = items.map do |item|
        reference(item.except(:children).compact.merge(Parent: parent))
      end
      references.each_cons(2) do |previous, following|
        previous.data[:Next] = following
        following.data[:Prev] = previous
      end
      items.zip(references) do |item, reference|
        next if item[:children].empty?

        link_outline_items(reference, item[:children])
        reference.data[:Count] = -item[:children].size
      end
      return if references.empty?

      parent.data[:First] = references.first
      parent.data[:Last] = references.last
    end

    # The matrix that draws the page's visible box at its new place, and the new page's size; nil when it stays put.
    def transformation(page)
      return nil unless @page_size || @orientation

      media = media_box(page)
      visible = visible_box(page)
      left, bottom, right, top = visible
      width = right - left
      height = top - bottom
      rotation = rotation(page)
      shown_width, shown_height = (rotation % 180).zero? ? [width, height] : [height, width]
      turn = @orientation && shown_width != shown_height && (shown_width > shown_height) != (@orientation == :landscape)
      final_width, final_height = turn ? [shown_height, shown_width] : [shown_width, shown_height]
      # Four decimals, as combine_pdf writes it: the same labels print the same.
      scale = @page_size ? [@page_size[0] / final_width, @page_size[1] / final_height].min.round(4) : 1.0
      page_width, page_height = @page_size || [final_width, final_height]
      return nil if rotation.zero? && !turn && visible == media && left.zero? && bottom.zero? && [width, height] == [page_width, page_height]

      matrix = [1.0, 0.0, 0.0, 1.0, -left, -bottom]
      matrix = multiply(matrix, ROTATIONS.fetch(rotation).call(width, height)) unless rotation.zero?
      matrix = multiply(matrix, QUARTER_TURN.call(shown_width, shown_height)) if turn
      matrix = multiply(matrix, [scale, 0.0, 0.0, scale, 0.0, 0.0])
      [matrix, page_width, page_height, final_width * scale, final_height * scale]
    end

    # The old content, clipped to the visible box, drawn through the matrix on a page of the new size.
    def reshape(dictionary, page, matrix, width, height, content_width, content_height)
      dictionary[:MediaBox] = [0, 0, width, height]
      prefix = reference({})
      prefix.stream = "q\n0 0 #{PDF::Core.real(content_width)} #{PDF::Core.real(content_height)} re W n\n#{PDF::Core.real_params(matrix)} cm\n"
      suffix = reference({})
      suffix.stream = +"\nQ\n"
      dictionary[:Contents] = [prefix, *contents(page[:Contents]), suffix]
    end

    def contents(value)
      resolved = @reader.resolve(value)
      value = resolved if resolved.is_a?(Array)
      Array(value).filter_map { |content| @copier.copy(content) if content.is_a?(PDF::Core::Reader::Ref) }
    end

    # Annotation rectangles follow the content they sit on.
    # An annotation listed by two pages, or an /Annots array two pages share, moves once.
    def move_annotations(annotations, matrix, moved)
      annotations = annotations.data if annotations.is_a?(PDF::Core::Reference)
      Array(annotations).each do |annotation|
        dictionary = annotation.is_a?(PDF::Core::Reference) ? annotation.data : annotation
        next if moved.key?(dictionary) || !dictionary.is_a?(Hash) || !(rectangle = plain_box(dictionary[:Rect]))

        moved[dictionary] = true
        x1, y1 = apply(matrix, rectangle[0], rectangle[1])
        x2, y2 = apply(matrix, rectangle[2], rectangle[3])
        x1, x2 = x2, x1 if x1 > x2
        y1, y2 = y2, y1 if y1 > y2
        dictionary[:Rect] = [x1, y1, x2, y2]
        move_quadrilaterals(dictionary, matrix) if dictionary.key?(:QuadPoints)
        turn_appearances(dictionary, matrix) unless matrix[1].zero? && matrix[2].zero? && matrix[0].positive?
      end
    end

    # The points can be shared. Write one new array, preserving their order and any incomplete source unchanged.
    def move_quadrilaterals(annotation, matrix)
      points = value_of(annotation[:QuadPoints])
      return unless points.is_a?(Array) && points.size.modulo(8).zero?

      a, b, c, d, e, f = matrix
      moved = Array.new(points.size)
      index = 0
      while index < points.size
        x = numeric(value_of(points[index]))
        y = numeric(value_of(points[index + 1]))
        return unless x && y

        moved[index] = a * x + c * y + e
        moved[index + 1] = b * x + d * y + f
        index += 2
      end
      annotation[:QuadPoints] = moved
    end

    # Viewers fit an appearance's box into its Rect without turning it: a turned page turns its appearances
    # through their /Matrix. They are copies, so a form also drawn elsewhere keeps its own.
    def turn_appearances(annotation, matrix)
      appearances = annotation[:AP]
      appearances = appearances.data if appearances.is_a?(PDF::Core::Reference)
      return unless appearances.is_a?(Hash)

      linear = [*matrix.first(4), 0.0, 0.0]
      annotation[:AP] = appearances.transform_values do |appearance|
        states = (appearance.is_a?(PDF::Core::Reference) && !appearance.stream?) ? appearance.data : appearance
        next turned_form(appearance, linear) unless states.is_a?(Hash)

        states.transform_values { turned_form(_1, linear) }
      end
    end

    def turned_form(form, linear)
      return form unless form.is_a?(PDF::Core::Reference) && form.stream? && form.data.is_a?(Hash)

      own = plain_matrix(form.data[:Matrix])
      return form unless own

      reference(form.data.merge(Matrix: multiply(own, linear))).tap { |copy| copy.stream = form.stream }
    end

    def plain_matrix(values)
      return [1.0, 0.0, 0.0, 1.0, 0.0, 0.0] if values.nil?
      return nil unless values.is_a?(Array) && values.size == 6

      numbers = values.map { numeric(_1) }
      numbers.all? ? numbers : nil
    end

    def plain_box(values)
      return nil unless values.is_a?(Array) && values.size == 4

      numbers = values.map { numeric(_1) }
      numbers.any?(&:nil?) ? nil : numbers
    end

    def apply(matrix, x, y)
      a, b, c, d, e, f = matrix
      [a * x + c * y + e, b * x + d * y + f]
    end
  end
end
