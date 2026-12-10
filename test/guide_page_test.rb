# frozen_string_literal: true

require_relative "test_helper"
require "cgi"
require "openssl"
require "gamba/prawn"
require "gamba/minitest"
require_relative "support/cmyk_profile"

# Every Ruby sample of docs/guide.html runs, one test each, in a directory holding the files it names: a whole
# program as it is, a fragment on `document.` on a native document, any other fragment inside a Prawn document.
# Each draws the strings it passes to `text`, and a sample that shows an exception in a comment raises it.
class GuidePageTest < Minitest::Test
  PAGE = File.join(Oracle::ROOT, "docs/guide.html")
  DATA_DIRECTORY = File.join(Oracle::ROOT, "corpus/cache/prawn/data")
  CODE = %r{<pre><code class="language-ruby">(.*?)</code></pre>}m
  PROGRAM = /\A(?:require |Prawn::Document|Gamba\.|invoice = |\w+ = Gamba\.)/
  RETURNED = /# => (\d+)\s*\z/
  RAISED = /^# ([A-Z]\w*(?:::[A-Z]\w*)+): (.+)$/
  FILES = {
    "Inter.ttf" => "fonts/DejaVuSans.ttf", "Inter-Regular.ttf" => "fonts/DejaVuSans.ttf",
    "Inter-Bold.ttf" => "fonts/DejaVuSans-Bold.ttf", "DejaVuSans.ttf" => "fonts/DejaVuSans.ttf", "chart.png" => "images/dice.png",
    "photo.jpg" => "images/pigs.jpg", "InterVariable.ttf" => File.join(Oracle::ROOT, "test/fixtures/fonts/Inter-Variable-Subset.ttf"),
    "TwemojiMozilla.ttf" => File.join(Oracle::ROOT, "test/fixtures/fonts/Twemoji-Subset.ttf")
  }.freeze
  # Samples that need more than a Ruby process, keyed by their first line.
  NOT_RUN = {
    "# Gemfile" => "a Gemfile line",
    "def show" => "a Rails controller action, as test/rails/rails_test.rb renders one",
    "# app/views/invoices/show.pdf.rb" => "a Rails template, as test/rails/rails_test.rb renders one"
  }.freeze

  Product = Struct.new(:name, :price, :brand, :url)

  # The document class the first native sample draws.
  InvoiceLines = Struct.new(:invoice) do
    def call(document)
      document.table(invoice.lines.map { |line| {item: line.name, quantity: line.quantity.to_s} })
    end
  end

  def self.samples
    File.read(PAGE, encoding: Encoding::UTF_8).scan(CODE).map { |(html)| CGI.unescapeHTML(html.gsub(%r{</?span[^>]*>}, "")) }
  end

  def setup
    skip CORPUS_MISSING_MESSAGE unless File.directory?(DATA_DIRECTORY)
  end

  samples.each_with_index do |sample, index|
    define_method("test_sample_#{index + 1}_#{sample.lines.first.scan(/\w+/).first(3).join("_")}") { check(sample) }
  end

  def test_the_samples_left_out_are_on_the_page
    assert_equal NOT_RUN.keys.sort, self.class.samples.map { _1.lines.first.chomp }.select { NOT_RUN.key?(_1) }.sort
  end

  private

  def check(sample)
    skip NOT_RUN.fetch(sample.lines.first.chomp) if NOT_RUN.key?(sample.lines.first.chomp)
    require_verapdf if sample.include?("assert_pdf_a")

    in_directory do
      if (raised = sample[RAISED])
        error = assert_raises(Object.const_get(raised[RAISED, 1])) { run_sample(sample) }
        assert_equal raised[RAISED, 2], error.message
      else
        pdf = run_sample(sample)
        check_pdf(pdf, sample) if pdf
      end
    end
  end

  # The PDF the sample writes, renders or returns, or nil when it makes none (an assertion, a setting).
  def run_sample(sample)
    if sample.match?(PROGRAM)
      result = context(self, locals).eval(sample, PAGE)
      assert_equal Integer(sample[RETURNED, 1]), result if sample.match?(RETURNED)
      written = Dir["*.pdf"] - fixtures
      assert_operator written.size, :<=, 1
      return File.binread(written.first) if written.one?

      pdf_of(result)
    elsif sample.include?("document.")
      document = Gamba::Document.new(pdf_a: sample.include?("factur_x"))
      document.style :title, size: 18, weight: :bold
      context(self, locals.merge(document:)).eval(sample, PAGE)
      document.to_s
    else
      prawn = Prawn::Document.new
      context(prawn, locals.merge(lines: locals[:lines].map { |line| line.values.map(&:to_s) })).eval(sample, PAGE)
      prawn.render
    end
  end

  def pdf_of(result)
    case result
    when Gamba::Document then result.to_s
    when Prawn::Document then result.render
    when String then result if result.start_with?("%PDF")
    end
  end

  def context(receiver, values)
    receiver.instance_eval { binding }.tap { |binding| values.each { |name, value| binding.local_variable_set(name, value) } }
  end

  def check_pdf(pdf, sample)
    previous_password = Gamba::PdfCheck.password
    Gamba::PdfCheck.password = sample[/user_password: "([^"]*)"/, 1]
    assert_valid_pdf pdf
    sample.scan(/\btext "([^"#]+)"/).each { |(string)| assert_pdf_text pdf, string }
  ensure
    Gamba::PdfCheck.password = previous_password
  end

  def in_directory(&)
    Dir.mktmpdir do |directory|
      FILES.each { |name, path| FileUtils.ln_s(File.expand_path(path, DATA_DIRECTORY), File.join(directory, name)) }
      Dir.chdir(directory) do
        write_fixtures
        yield
      end
    end
  end

  def fixtures
    %w[letterhead.pdf terms.pdf order.pdf label-1.pdf label-2.pdf labels.pdf]
  end

  def write_fixtures
    File.binwrite("PSOcoated_v3.icc", CmykProfile.bytes)
    File.write("logo.svg", %(<svg xmlns="http://www.w3.org/2000/svg" width="120" height="40"><rect width="120" height="40" fill="#c2361b"/></svg>))
    FileUtils.cp(File.join(Oracle::ROOT, "test/fixtures/factur_x_en16931.xml"), "factur-x.xml")
    Prawn::Document.generate("letterhead.pdf") { text "Example SAS" }
    Prawn::Document.generate("terms.pdf") do
      text "Terms, page 1"
      start_new_page
      text "Terms, page 2"
    end
    Prawn::Document.generate("order.pdf") do
      text_field "name", at: [0, 700], width: 200, height: 20
      check_box "terms", at: [0, 670]
    end
    File.binwrite("label-1.pdf", pages_pdf("Label 1"))
    File.binwrite("label-2.pdf", pages_pdf("Label 2"))
    File.binwrite("labels.pdf", pages_pdf("Label 1", "Label 2", "Label 3", "Label 4"))
    write_certificate
  end

  def write_certificate
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = 1
    certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse("/CN=alice")
    certificate.public_key = key.public_key
    certificate.not_before = Time.now - 60
    certificate.not_after = Time.now + 3600
    certificate.sign(key, OpenSSL::Digest.new("SHA256"))
    File.write("alice.key", key.to_pem)
    File.write("alice.crt", certificate.to_pem)
  end

  def locals
    @locals ||= {
      invoice: invoice_without_seller_electronic_address,
      paragraphs: ["Thank you for your order.", "Goods remain ours until paid in full."],
      product: Product.new("Post", "10,00 €", "Example", "https://example.com/post"),
      products: [Product.new("Post", "10,00 €", "Example", "https://example.com/post"), Product.new("Book", "12,00 €", "Example", "https://example.com/book")],
      terms: "Payment within 30 days.",
      lines: [
        {sku: "A-1", description: "Gadget", quantity: 2, total: "20,00"},
        {sku: "B-2", description: "Gizmo", quantity: 1, total: "5,00"},
        {sku: "C-3", description: "Widget", quantity: 3, total: "9,00"}
      ],
      columns: {sku: {title: "SKU"}, description: {}, quantity: {title: "Qty", align: :right}, total: {align: :right}},
      pdf: invoice_pdf,
      expected_pdf: invoice_pdf,
      payslip_pdf:,
      cover: pages_pdf("Cover"),
      report: pages_pdf(*(1..6).map { "Report, page #{_1}" }),
      appendix: pages_pdf(*(1..3).map { "Appendix, page #{_1}" })
    }
  end

  # A PDF with one page for each of the strings.
  def pages_pdf(*strings)
    Prawn::Document.new do |pdf|
      strings.each_with_index do |string, index|
        pdf.start_new_page if index.positive?
        pdf.text string
      end
    end.render
  end

  # Two pages, encrypted: its owner password is the one the signing sample gives.
  def payslip_pdf
    Prawn::Document.new do
      text "Payslip"
      start_new_page
      text "Signatures"
      encrypt_document(user_password: "alice", owner_password: "owner")
    end.render
  end

  def invoice_without_seller_electronic_address
    Gamba::Invoice.new(
      number: "INV-2026-0001", issued_on: Date.new(2026, 11, 12), due_on: Date.new(2026, 12, 12),
      seller: {name: "Example SAS", legal_id: {id: "123456789", scheme: "0002"}, vat: "FR32123456789",
               address: {lines: "1 Example Street", postcode: "75001", city: "Paris", country: "FR"}},
      buyer: {name: "Alice Martin", address: {lines: "2 Example Avenue", postcode: "69001", city: "Lyon", country: "FR"},
              electronic_address: {id: "alice@example.com", scheme: "EM"}},
      lines: [{name: "Post", quantity: 2, unit_price: "50.00", vat_rate: 20}],
      notes: %w[PMT PMD AAB].map { |subject| {text: "Payment terms.", subject:} }
    )
  end

  def invoice_pdf
    @invoice_pdf ||= Gamba.document(pdf_a: true, margin: 36) do |document|
      document.register_font "DejaVu", normal: File.join(DATA_DIRECTORY, "fonts/DejaVuSans.ttf")
      document.style :default, font: "DejaVu", size: 21
      document.text "Invoice INV-2026-0001"
    end.to_s
  end
end
