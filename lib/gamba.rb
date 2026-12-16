# frozen_string_literal: true

require_relative "gamba/version"

# The engine answers Prawn's API under Gamba::Prawn, and pdf-core's under Gamba::PDF. require "gamba/prawn" first
# gives these modules Prawn's own top-level names, Prawn and PDF, so that Prawn::Document is named as Prawn names it.
module Gamba
  if @prawn_names
    ::Prawn = Module.new unless defined?(::Prawn)
    ::PDF = Module.new unless defined?(::PDF)
    Prawn = ::Prawn
    PDF = ::PDF
  else
    module Prawn
    end

    module PDF
    end
  end
end

module Gamba
  module Prawn
    # Prawn extensions check Prawn::VERSION: we report the version of the API we mirror.
    VERSION = "2.5.0"
    BASEDIR = File.expand_path("..", __dir__)
    DATADIR = File.join(BASEDIR, "data")
    FLOAT_PRECISION = 1.0e-9

    class << self
      attr_accessor :debug

      def verify_options(accepted, actual)
        return unless debug || $DEBUG

        unknown = actual.keys - Array(accepted)
        raise Errors::UnknownOption, "\nDetected unknown option(s): #{unknown.inspect}\nAccepted options are: #{Array(accepted).inspect}" unless unknown.empty?

        yield if block_given?
      end
    end
  end
end

require_relative "gamba/errors"
require_relative "gamba/pdf"
require_relative "gamba/pdf/reference"
require_relative "gamba/pdf/writer"
require_relative "gamba/pdf/outline_node"
require_relative "gamba/page_geometry"
require_relative "gamba/encoding"
require_relative "gamba/graphic_state"
require_relative "gamba/page"
require_relative "gamba/transformation_stack"
require_relative "gamba/graphics/color"
require_relative "gamba/graphics/style"
require_relative "gamba/graphics/patterns"
require_relative "gamba/graphics"
require_relative "gamba/text"
require_relative "gamba/text/formatted/parser"
require_relative "gamba/text/formatted/fragment"
require_relative "gamba/text/formatted/arranger"
require_relative "gamba/text/formatted/line_wrap"
require_relative "gamba/text/formatted/wrap"
require_relative "gamba/text/formatted/box"
require_relative "gamba/text/box"
require_relative "gamba/annotations"
require_relative "gamba/forms"
require_relative "gamba/signing"
require_relative "gamba/stamp"
require_relative "gamba/watermark"
require_relative "gamba/output_intent"
require_relative "gamba/icc_profile"
require_relative "gamba/measurements"
require_relative "gamba/view"
require_relative "gamba/images"
require_relative "gamba/images/png_decoder"
require_relative "gamba/images/image"
require_relative "gamba/barcodes"
require_relative "gamba/repeater"
require_relative "gamba/grid"
require_relative "gamba/outline"
require_relative "gamba/table"
require_relative "gamba/table/cells"
require_relative "gamba/table/cell"
require_relative "gamba/table/cell/kinds"
require_relative "gamba/security"
require_relative "gamba/pdf_a"
require_relative "gamba/invoice"
require_relative "gamba/invoice/cross_industry_invoice"
require_relative "gamba/invoice/rules"
require_relative "gamba/invoice/xml_reader"
require_relative "gamba/tagging"
require_relative "gamba/pdf_a/srgb_profile"
require_relative "gamba/document/internals"
require_relative "gamba/document/streaming"
require_relative "gamba/document/bounding_box"
require_relative "gamba/document/span"
require_relative "gamba/document/column_box"
require_relative "gamba/document"
require_relative "gamba/font"
require_relative "gamba/fonts/afm"

# TrueType fonts load on first use: a document of standard fonts never needs them.
module Gamba
  module TrueType
    autoload :Error, ::File.expand_path("gamba/true_type/file", __dir__)
    autoload :File, ::File.expand_path("gamba/true_type/file", __dir__)
    autoload :Cmap, ::File.expand_path("gamba/true_type/cmap", __dir__)
    autoload :Subset, ::File.expand_path("gamba/true_type/subset", __dir__)
    autoload :SimpleSubsets, ::File.expand_path("gamba/true_type/simple_subsets", __dir__)
    autoload :CffSubset, ::File.expand_path("gamba/true_type/cff_subset", __dir__)
    autoload :OpenTypeLayout, ::File.expand_path("gamba/true_type/open_type_layout", __dir__)
    autoload :Woff, ::File.expand_path("gamba/true_type/woff", __dir__)
    autoload :Woff2, ::File.expand_path("gamba/true_type/woff2", __dir__)
    autoload :Instance, ::File.expand_path("gamba/true_type/instance", __dir__)
  end
end

module Gamba
  module Prawn
    # prawn-svg's API, loaded on first use.
    autoload :SVG, ::File.expand_path("gamba/svg", __dir__)
    autoload :Svg, ::File.expand_path("gamba/svg", __dir__)

    module Fonts
      %i[TTF TTC DFont].each { autoload _1, ::File.expand_path("gamba/fonts/ttf", __dir__) }
      autoload :OTF, ::File.expand_path("gamba/fonts/otf", __dir__)
    end

    class Font
      %i[TTF TTC DFont].each { autoload _1, ::File.expand_path("gamba/fonts/ttf", __dir__) }
    end
  end
end

module Gamba
  autoload :Combine, ::File.expand_path("gamba/combine", __dir__)
  autoload :Fill, ::File.expand_path("gamba/fill", __dir__)
  autoload :Copier, ::File.expand_path("gamba/copier", __dir__)
  autoload :IncrementalSignature, ::File.expand_path("gamba/incremental_signature", __dir__)
  autoload :ImportedPage, ::File.expand_path("gamba/imported_page", __dir__)
  autoload :PageBoxes, ::File.expand_path("gamba/page_boxes", __dir__)
  autoload :Document, ::File.expand_path("gamba/native/document", __dir__)
  autoload :Layout, ::File.expand_path("gamba/native/layout", __dir__)
  autoload :Hyphenation, ::File.expand_path("gamba/hyphenation", __dir__)

  # A document written with Gamba's own API: Gamba.document(page_size: "A4") { |document| document.text "Hello" }.
  # See Gamba::Document::OPTIONS for the options; Prawn's API stays reachable through Gamba::Document#prawn.
  # With to: (a file name or an IO), each page is written as soon as the next one starts, and the document is closed
  # after the block: see Gamba::Document#close.
  def self.document(**options)
    document = Document.new(**options)
    return document unless block_given?
    return document.tap { yield _1 } unless options[:to]

    # Leaving the block any way but its end (an error, break, throw, return) leaves no file behind.
    begin
      yield document
      # A page that failed to be written, its error rescued in the block, still leaves no PDF: close says so.
      document.close if document.__send__(:gamba_stream_open?) || document.__send__(:gamba_stream_failed?)
    ensure
      document.abandon
    end
    document
  end

  class << self
    # A font file, set once for the whole application, that Gamba's own API draws a character with when the
    # text's font and the document's fallback_fonts all lack it.
    attr_reader :last_resort_font

    def last_resort_font=(file)
      unless file.nil? || last_resort_font?(file)
        raise ArgumentError, "last_resort_font takes the path of a TrueType, OpenType, TrueType collection, WOFF or WOFF 2 font file, " \
          "named for what it holds (.ttf or .otf, .ttc, .woff, .woff2), such as \"fonts/NotoSans-Regular.ttf\": #{file.inspect} is none"
      end

      @last_resort_font = file && ::File.expand_path(file)
    end

    private

    # What the first bytes say the file holds, and the extensions Prawn loads that from: a collection read as a
    # single font never finishes rendering.
    EXTENSIONS_BY_SIGNATURE = {
      "\x00\x01\x00\x00".b => %w[.ttf .otf], "true".b => %w[.ttf .otf], "OTTO".b => %w[.otf .ttf], "ttcf".b => %w[.ttc], "wOFF".b => %w[.woff], "wOF2".b => %w[.woff2]
    }.freeze
    private_constant :EXTENSIONS_BY_SIGNATURE

    def last_resort_font?(file)
      return false if !file.is_a?(String) && !file.respond_to?(:to_path)
      return false unless ::File.file?(file)

      EXTENSIONS_BY_SIGNATURE.fetch(::File.binread(file, 4).to_s.b, []).include?(::File.extname(file).downcase)
    end
  end

  # The pages of other PDF files, one after the other in a new one:
  # Gamba.combine([label, {pdf: report, pages: 1..3, rotate: 90, outline: "Report"}], page_size: [288, 432]).
  # See Gamba::Combine#initialize and #call for the options.
  def self.combine(sources, page_size: nil, orientation: nil)
    Combine.new(page_size:, orientation:).call(sources)
  end

  # A PDF form (bytes, or an IO) with its fields set: Gamba.fill(form, "name" => "Alice", "terms" => true). Fields go by
  # full name; a check box takes true or false, radio buttons and choices the value to choose. flatten: true draws the
  # values into the pages and leaves no form. font: a TrueType or OpenType file the values are drawn in, its glyphs
  # embedded, as PDF/A and PDF/UA ask, rather than in Helvetica; fields named "flatten" or "font" go in values.
  def self.fill(pdf, values = {}, flatten: false, font: nil, **named)
    Fill.new(values.merge(named), flatten:, font:).call([pdf])
  end

  # A PDF (bytes, or an IO) signed by an incremental update, its bytes kept as they are: a document signed already
  # keeps its signatures valid. Takes the options of Gamba::Signing#sign; appearance: places the box on a page of the
  # PDF, in points from its lower left corner. An encrypted PDF opens with password:, its user or owner one, and its
  # appended objects are encrypted with its key: the owner password signs whatever the file's permissions say.
  def self.sign(pdf, certificate:, key: nil, signer: nil, chain: [], timestamp: nil, reason: nil, location: nil, contact: nil, signed_at: Time.now,
    appearance: nil, password: "")
    raise ArgumentError, "password is #{password.class}: give a String" unless password.is_a?(String)

    signing = Signing.options(certificate:, key:, signer:, chain:, timestamp:, reason:, location:, contact:, signed_at:)
    IncrementalSignature.new(signing, appearance: appearance && Signing.box(appearance), password:).call(pdf)
  end

  # Text made safe to put between the tags of inline formatting (inline_format: true): &, < and > become &amp;, &lt;
  # and &gt;, the only references the markup reads, so the text is drawn as it is. ERB::Util.html_escape (h) and Rails'
  # tag helpers also encode ' and ", which the markup draws as typed. Not for an attribute's value, such as href.
  def self.escape_markup(text)
    text = text.to_s
    raise Prawn::Errors.invalid_text(text) unless text.valid_encoding?

    Prawn::Text::Formatted::Parser.escape(text)
  end

  # The number of pages of a PDF (bytes, or an IO).
  def self.page_count(pdf)
    PDF::Core::Reader.new(pdf.respond_to?(:read) ? pdf.read : pdf.to_s).pages.size
  end

  # A PDF in parts of every pages each, the last one shorter: each a PDF of its own, as Gamba.combine writes it.
  def self.split(pdf, every: 1)
    raise ArgumentError, "every is #{every.inspect}: give a number of pages, 1 or more" unless every.is_a?(Integer) && every.positive?

    bytes = pdf.respond_to?(:read) ? pdf.read : pdf.to_s
    count = page_count(bytes)
    raise Prawn::Errors::MalformedPDF, "This PDF has no pages" if count.zero?

    (1..count).each_slice(every).map { |numbers| combine([{pdf: bytes, pages: numbers}]) }
  end

  # Loads what Gamba otherwise loads on first use, SVG support included: call it before a server forks its
  # workers, so they share that memory instead of each loading its own copy.
  def self.eager_load!
    [TrueType::File, TrueType::Subset, Prawn::Fonts::TTF, Combine, ImportedPage, Barcodes::QRCode, PDF::Core::Reader, Document, Hyphenation]
    require "gamba/svg"
  end
end

module Gamba
  module PDF
    module Core
      autoload :Reader, ::File.expand_path("gamba/pdf/reader", __dir__)
      autoload :Decryption, ::File.expand_path("gamba/pdf/decryption", __dir__)
    end
  end
end

Gamba::Prawn.image_handler.register(Gamba::Prawn::Images::JPG)
Gamba::Prawn.image_handler.register(Gamba::Prawn::Images::PNG)

require_relative "gamba/railtie" if defined?(Rails::Railtie)
