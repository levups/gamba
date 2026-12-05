# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "tempfile"
require "gamba/prawn"
require_relative "support/pdf_objects"

# PDF/A-3b and Factur-X, checked by veraPDF (brew install verapdf) and by Mustang, the Factur-X validator, when
# they are installed: MUSTANG_JAR names Mustang's CLI jar, JAVA the Java it runs on.
class PdfATest < Minitest::Test
  MUSTANG_JAR = ENV.fetch("MUSTANG_JAR", File.expand_path("~/.cache/gamba-tools/Mustang-CLI.jar"))
  JAVA = ENV.fetch("JAVA", ["/opt/homebrew/opt/openjdk/bin/java", "java"].find { system(_1, "-version", err: File::NULL, out: File::NULL) })
  DATA_DIRECTORY = File.join(Oracle::ROOT, "corpus/cache/prawn/data")
  INVOICE_XML = File.read(File.join(__dir__, "fixtures/factur_x_en16931.xml"), encoding: Encoding::UTF_8)

  def setup
    skip CORPUS_MISSING_MESSAGE unless File.directory?(DATA_DIRECTORY)
  end

  def test_a_factur_x_invoice_is_valid_pdf_a_3b
    assert_valid_pdf_a factur_x_invoice
  end

  def test_a_signed_document_stays_valid_pdf_a_3b
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = 1
    certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse("/CN=Alice Martin")
    certificate.public_key = key.public_key
    certificate.not_before = Time.now - 60
    certificate.not_after = Time.now + 3600
    certificate.sign(key, OpenSSL::Digest.new("SHA256"))
    data = DATA_DIRECTORY
    document = Prawn::Document.new(pdf_a: true) do
      font "#{data}/fonts/DejaVuSans.ttf"
      text "Signed"
    end
    unsigned = document.render
    document.sign(certificate:, key:)

    assert_raises(Prawn::Errors::PdfAViolation) { Gamba.sign(unsigned, certificate:, key:, appearance: {at: [36, 140]}) }
    assert_valid_pdf_a document.render
    assert_valid_pdf_a Gamba.sign(unsigned, certificate:, key:)
    assert_valid_pdf_a Gamba.sign(document.render, certificate:, key:)
  end

  def test_images_transparency_gradients_and_links_stay_valid_pdf_a_3b
    data = DATA_DIRECTORY
    pdf = Prawn::Document.new(pdf_a: true) do
      font "#{data}/fonts/DejaVuSans.ttf"
      image "#{data}/images/dice.png", width: 150
      transparent(0.5) { fill_circle [300, 500], 40 }
      fill_gradient [0, 300], [200, 300], "ff0000", "0000ff"
      fill_rectangle [0, 300], 200, 50
      formatted_text [{text: "link", link: "https://example.com"}]
    end.render

    assert_valid_pdf_a pdf
  end

  def test_a_page_imported_from_pdf_2_0_leaves_the_document_pdf_1_7
    data = DATA_DIRECTORY
    page = Prawn::Document.new do
      font "#{data}/fonts/DejaVuSans.ttf"
      text "Post"
    end.render.sub(/\A%PDF-\d\.\d/, "%PDF-2.0")
    pdf = Prawn::Document.new(pdf_a: true) { pdf_page page }.render

    assert pdf.start_with?("%PDF-1.7\n")
    assert_valid_pdf_a pdf
  end

  def test_a_factur_x_invoice_rendered_twice_embeds_its_xml_and_metadata_once
    data = DATA_DIRECTORY
    document = Prawn::Document.new(pdf_a: true) do
      font "#{data}/fonts/DejaVuSans.ttf"
      text "Invoice"
    end
    document.factur_x INVOICE_XML, profile: :en16931
    document.render
    second = PdfObjects.new(document.render)

    %w[/EmbeddedFile /Filespec /Metadata].each { |type| assert_equal 1, second.of_type(type).size, type }
  end

  def test_a_factur_x_invoice_passes_mustang_with_french_rules
    skip "Mustang or Java is not installed" unless JAVA && File.exist?(MUSTANG_JAR)

    with_pdf_file(factur_x_invoice) do |path|
      report, = Open3.capture2e(JAVA, "-jar", MUSTANG_JAR, "--action", "validate", "--source", path, "--no-notices")
      summary = report[/Parsed PDF:.*/]
      assert_match(/Parsed PDF:valid XML:valid/, summary, report)
      assert_match(/Errors:\[\]/, summary, report)
    end
  end

  def test_the_invoice_xml_is_attached_as_factur_x_asks
    with_pdf_file(factur_x_invoice) do |path|
      assert_match(/factur-x\.xml/, Open3.capture2("qpdf", "--list-attachments", path).first)
      xml, = Open3.capture2("qpdf", "--show-attachment=factur-x.xml", path)
      assert_equal INVOICE_XML, xml.force_encoding(Encoding::UTF_8)
    end
  end

  def test_the_xmp_metadata_declares_pdf_a_3b_and_the_factur_x_profile
    xmp = factur_x_invoice[%r{<x:xmpmeta.*</x:xmpmeta>}m]

    assert_includes xmp, "<pdfaid:part>3</pdfaid:part>"
    assert_includes xmp, "<pdfaid:conformance>B</pdfaid:conformance>"
    assert_includes xmp, "<fx:ConformanceLevel>EN 16931</fx:ConformanceLevel>"
    assert_includes xmp, "<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">Invoice INV-2026-0001</rdf:li></rdf:Alt></dc:title>"
  end

  def test_standard_fonts_cannot_be_embedded
    error = assert_raises(Prawn::Errors::PdfAViolation) { Prawn::Document.new(pdf_a: true) { text "Helvetica" } }
    assert_match(/TrueType or OpenType/, error.message)
  end

  def test_encryption_is_refused
    assert_raises(Prawn::Errors::PdfAViolation) { Prawn::Document.new(pdf_a: true) { encrypt_document } }
  end

  # veraPDF rule 6.2.4.3-3: DeviceCMYK needs a CMYK output intent, and Gamba writes an sRGB one.
  def test_cmyk_colors_are_refused
    assert_raises(Prawn::Errors::PdfAViolation) { Prawn::Document.new(pdf_a: true) { fill_color 0, 0, 0, 50 } }
    assert_raises(Prawn::Errors::PdfAViolation) { Prawn::Document.new(pdf_a: true) { stroke_color [0, 0, 0, 50] } }
    assert_raises(Prawn::Errors::PdfAViolation) do
      Prawn::Document.new(pdf_a: true) { fill_gradient from: [0, 100], to: [100, 0], stops: [[0, [0, 0, 0, 50]], [1, [0, 50, 0, 0]]] }
    end

    assert_equal "336699", Prawn::Document.new(pdf_a: true) { fill_color "336699" }.fill_color
  end

  # Kept, the refused colour would raise again from each new page, far from the call that set it.
  def test_a_refused_cmyk_color_is_not_kept
    document = Prawn::Document.new(pdf_a: true)
    assert_raises(Prawn::Errors::PdfAViolation) { document.fill_color 0, 0, 0, 50 }
    assert_raises(Prawn::Errors::PdfAViolation) { document.stroke_color 0, 0, 0, 50 }

    document.start_new_page

    assert_equal "000000", document.fill_color
    assert_equal "000000", document.stroke_color
  end

  def test_a_refused_cmyk_gradient_says_it_as_written
    error = assert_raises(Prawn::Errors::PdfAViolation) do
      Prawn::Document.new(pdf_a: true) { fill_gradient from: [0, 100], to: [100, 0], stops: [[0, [0, 0, 0, 50]], [1, [0, 50, 0, 0]]] }
    end

    assert_includes error.message, "the gradient color [0, 0, 0, 50] is CMYK"
  end

  def test_cmyk_jpegs_are_refused_by_their_path
    image = File.expand_path("../corpus/cache/prawn/data/images/fractal.jpg", __dir__)
    skip CORPUS_MISSING_MESSAGE unless File.exist?(image)

    error = assert_raises(Prawn::Errors::PdfAViolation) { Prawn::Document.new(pdf_a: true) { image image } }

    assert_includes error.message, "the image #{image} is CMYK"
  end

  def test_factur_x_needs_a_pdf_a_document
    assert_raises(Prawn::Errors::PdfAViolation) { Prawn::Document.new { factur_x INVOICE_XML } }
  end

  private

  def factur_x_invoice
    data = DATA_DIRECTORY
    xml = INVOICE_XML
    Prawn::Document.new(pdf_a: true, info: {Title: "Invoice INV-2026-0001", CreationDate: Time.utc(2026, 11, 1)}) do
      font "#{data}/fonts/DejaVuSans.ttf"
      text "Invoice INV-2026-0001"
      table([["Widget", "2", "€2,000.00"]])
      factur_x xml, profile: :en16931
    end.render
  end

  def assert_valid_pdf_a(pdf)
    require_verapdf

    with_pdf_file(pdf) do |path|
      report, = Open3.capture2e("verapdf", "--flavour", "3b", "--format", "text", path)
      assert report.start_with?("PASS"), report
    end
  end

  def with_pdf_file(pdf)
    Tempfile.create(["pdf_a", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.flush
      yield file.path
    end
  end
end
