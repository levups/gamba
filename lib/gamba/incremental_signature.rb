# frozen_string_literal: true

module Gamba
  # Signs a PDF written elsewhere by an incremental update (ISO 32000-1 §7.5.6): its bytes stay as they are, a
  # signature already there among them, and the signature, its field, the page holding it and the form are appended
  # after them with a cross-reference section of their own, a table or a stream as the file's last one is. An
  # encrypted file's appended objects are encrypted with its key, the signature's Contents left in clear (§7.6.2).
  class IncrementalSignature
    # A reference to an object of the source, written with its generation.
    class SourceReference < PDF::Core::Reference
      def initialize(reference)
        super(reference.number, nil)
        @generation = reference.generation
      end

      def to_s
        "#{identifier} #{@generation} R"
      end
    end

    # The signature options of Signing.options, the appearance's box of Signing.box or nil, and the password that
    # opens an encrypted PDF.
    def initialize(signing, appearance: nil, password: "")
      @signing = signing
      @box = appearance
      @password = password
    end

    def call(pdf)
      bytes = (pdf.respond_to?(:read) ? pdf.read : pdf.to_s).b
      @reader = PDF::Core::Reader.new(bytes, password: @password)
      @decryption = @reader.decryption
      raise Prawn::Errors::EncryptedPDF, "this PDF's permissions forbid adding a signature: give its owner password" if @decryption && !@decryption.permits_signing?

      pages = @reader.pages
      raise ArgumentError, "a PDF to sign needs a page" if pages.empty?

      raise Prawn::Errors::PdfAViolation, "PDF/A embeds every font, and a visible signature draws in Helvetica: sign without appearance" if @box && pdf_a?

      page_number = @box ? @box[:page] : 1
      raise ArgumentError, "appearance page is #{page_number}: the PDF has #{pages.size}" if page_number > pages.size

      page_reference, = pages[page_number - 1]
      raise Prawn::Errors::MalformedPDF, "the PDF's pages are not objects of their own" unless page_reference.is_a?(PDF::Core::Reader::Ref)

      @next_number = @reader.next_object_number
      @written = {}
      @signature_number = append(Signing.dictionary(@signing))
      widget = {Type: :Annot, Subtype: :Widget, FT: :Sig, T: PDF::Core::LiteralString.new(field_name), V: reference(@signature_number),
                Rect: @box ? @box[:rect] : [0, 0, 0, 0], F: Signing::SIGNATURE_WIDGET_FLAGS, P: SourceReference.new(page_reference)}
      widget[:AP] = {N: appearance} if @box
      widget_reference = reference(append(widget))
      add_annotation(page_reference, widget_reference)
      add_field(widget_reference)
      raise Prawn::Errors::MalformedPDF, "the PDF's cross-reference data is damaged: repair it before signing" if @reader.rebuilt?

      update = write_update(bytes)
      Signing.fill(update, @signature_number, @signing, from: bytes.bytesize)
    end

    private

    # The signer, the time, the reason and the location in a form drawn as Gamba draws a document's.
    def appearance
      drawing = Fill::Appearances.new do |dictionary, content|
        reference(append(content ? PDF::Core::Reader::Stream.new(dictionary:, data: content) : dictionary))
      end
      drawing.text(Signing.appearance_text(@signing), @box[:width], @box[:height], @box[:size], multiline: true, cells: nil)
    end

    # Whether the XMP metadata declares a PDF/A part.
    def pdf_a?
      metadata = @reader.resolve(@reader.catalog[:Metadata])
      metadata.is_a?(PDF::Core::Reader::Stream) && @reader.decoded(metadata).include?("pdfaid:part")
    rescue PDF::Core::Reader::LimitExceeded
      raise
    rescue Prawn::Errors::MalformedPDF # metadata in a filter the reader does not decode: no PDF/A declaration read
      false
    end

    # A free field name: Signature1, or the first one after the fields the form has.
    def field_name
      Signing.free_field_name(field_names(Array(@reader.resolve(form[:Fields])), {}))
    end

    def field_names(fields, visited, prefix = nil, names = [])
      fields.each do |field|
        next if field.is_a?(PDF::Core::Reader::Ref) && visited[field.number]

        visited[field.number] = true if field.is_a?(PDF::Core::Reader::Ref)
        dictionary = @reader.resolve(field)
        next unless dictionary.is_a?(Hash)

        name = @reader.resolve(dictionary[:T])
        full_name = name.is_a?(String) ? [prefix, name].compact.join(".") : prefix
        names << full_name if full_name
        field_names(Array(@reader.resolve(dictionary[:Kids])), visited, full_name, names)
      end
      names
    end

    def form
      form = @reader.resolve(@reader.catalog[:AcroForm])
      form.is_a?(Hash) ? form : {}
    end

    # The widget in the page's annotations: the page is written anew, or the array of them when it is an object.
    def add_annotation(page_reference, widget_reference)
      page = @reader.object(page_reference.number)
      annotations = page[:Annots]
      if annotations.is_a?(PDF::Core::Reader::Ref) && @reader.resolve(annotations).is_a?(Array)
        rewrite(annotations, @reader.resolve(annotations) + [widget_reference])
      else
        rewrite(page_reference, page.merge(Annots: Array(@reader.resolve(annotations)) + [widget_reference]))
      end
    end

    # The field among the form's, which says signatures exist and the file is to be appended to.
    def add_field(widget_reference)
      root = @reader.trailer[:Root]
      form_reference = @reader.catalog[:AcroForm]
      fields = form[:Fields]
      if fields.is_a?(PDF::Core::Reader::Ref) && @reader.resolve(fields).is_a?(Array)
        rewrite(fields, @reader.resolve(fields) + [widget_reference])
        updated_form = form.merge(SigFlags: Signing::SIGNATURES_EXIST_APPEND_ONLY)
      else
        updated_form = form.merge(Fields: Array(@reader.resolve(fields)) + [widget_reference], SigFlags: Signing::SIGNATURES_EXIST_APPEND_ONLY)
      end
      if form_reference.is_a?(PDF::Core::Reader::Ref) && @reader.resolve(form_reference).is_a?(Hash)
        rewrite(form_reference, updated_form)
      else
        rewrite(root, @reader.catalog.merge(AcroForm: reference(append(updated_form))))
      end
    end

    def append(value)
      number = @next_number
      @next_number += 1
      @written[number] = [0, value]
      number
    end

    def rewrite(source_reference, value)
      @written[source_reference.number] = [source_reference.generation, value]
    end

    def reference(number)
      PDF::Core::Reference.new(number, nil)
    end

    # The source's references written with their generation, the values otherwise as the writer writes them.
    def serialize(value)
      PDF::Core.serialize(with_source_references(value))
    end

    def with_source_references(value)
      case value
      when PDF::Core::Reader::Ref then SourceReference.new(value)
      when Hash then value.transform_values { with_source_references(_1) }
      when Array then value.map { with_source_references(_1) }
      else value
      end
    end

    def write_update(bytes)
      update = bytes.dup
      update << "\n" unless update.end_with?("\n", "\r")
      offsets = {}
      @written.sort.each do |number, (generation, value)|
        offsets[number] = [update.bytesize, generation]
        update << "#{number} #{generation} obj\n" << object_body(number, generation, value) << "\nendobj\n"
      end
      trailer = @reader.trailer.slice(:Root, :Info, :ID, :Encrypt).merge(Size: @next_number, Prev: last_cross_reference_offset(bytes))
      cross_reference_stream?(bytes) ? write_cross_reference_stream(update, offsets, trailer) : write_cross_reference_table(update, offsets, trailer)
      update
    end

    # A stream compressed, then encrypted with its strings when the file is; the signature's Contents in clear.
    def object_body(number, generation, value)
      if value.is_a?(PDF::Core::Reader::Stream)
        data = Zlib::Deflate.deflate(value.data)
        dictionary = value.dictionary.merge(Filter: :FlateDecode)
        if @decryption
          data = @decryption.encrypt_stream(data, number, generation)
          dictionary = @decryption.encrypt_strings(dictionary, number, generation)
        end
        return "#{serialize(dictionary.merge(Length: data.bytesize))}\nstream\n".b << data << "\nendstream"
      end
      return serialize(value) unless @decryption

      encrypted = @decryption.encrypt_strings(value, number, generation)
      serialize((number == @signature_number) ? encrypted.merge(Contents: value[:Contents]) : encrypted)
    end

    def last_cross_reference_offset(bytes)
      bytes[/startxref\s+(\d+)\s*%%EOF\s*\z/n, 1]&.to_i || bytes.byteslice(bytes.rindex("startxref")..)[/\d+/n].to_i
    end

    def cross_reference_stream?(bytes)
      !bytes.byteslice(last_cross_reference_offset(bytes), 4).to_s.start_with?("xref")
    end

    def write_cross_reference_table(update, offsets, trailer)
      start = update.bytesize
      update << "xref\n"
      subsections(offsets.keys).each do |numbers|
        update << "#{numbers.first} #{numbers.size}\n"
        numbers.each { |number| update << format("%010d %05d n\r\n", *offsets[number]) }
      end
      update << "trailer\n#{serialize(trailer)}\nstartxref\n#{start}\n%%EOF\n"
    end

    # A stream of rows 1, offset, generation, itself among them (§7.5.8).
    def write_cross_reference_stream(update, offsets, trailer)
      number = trailer[:Size]
      start = update.bytesize
      offsets = offsets.merge(number => [start, 0])
      numbers = offsets.keys.sort
      data = numbers.map { |entry| [1, offsets[entry][0], offsets[entry][1]].pack("CNn") }.join
      dictionary = trailer.merge(Type: :XRef, Size: number + 1, W: [1, 4, 2], Index: subsections(numbers).flat_map { [_1.first, _1.size] }, Length: data.bytesize)
      update << "#{number} 0 obj\n#{serialize(dictionary)}\nstream\n" << data << "\nendstream\nendobj\nstartxref\n#{start}\n%%EOF\n"
    end

    def subsections(numbers)
      numbers.sort.slice_when { |previous, number| number != previous + 1 }.to_a
    end
  end
end
