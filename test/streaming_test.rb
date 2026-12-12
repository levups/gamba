# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"
require "open3"
require "pathname"
require "rbconfig"
require "stringio"
require "tempfile"

# Gamba.document(to:) writes each page once the next one starts: the file gives the pages the document gives when
# built, then written, and what needs a written page again is refused, saying why.
class StreamingTest < Minitest::Test
  DATA = File.join(Oracle::ROOT, "corpus/cache/prawn/data")
  IMAGE = File.join(DATA, "images/dice.png")
  FONT = File.join(DATA, "fonts/DejaVuSans.ttf")
  BOLD_FONT = File.join(DATA, "fonts/DejaVuSans-Bold.ttf")

  # A stream that appends what it is given, as a Rack 3 stream does, and keeps it, and when.
  class Recorder
    attr_reader :pieces

    def initialize
      @pieces = []
    end

    def write(bytes)
      @pieces << bytes.b
      bytes.bytesize
    end

    def <<(bytes)
      write(bytes)
      self
    end

    def bytes
      @pieces.join
    end
  end

  def setup
    skip CORPUS_MISSING_MESSAGE unless File.exist?(IMAGE)
  end

  def test_the_pages_are_those_of_the_document_written_once_built
    {plain: {}, pdf_a: {pdf_a: true, lang: "en", info: {Title: "Statement"}}, print: {watermark: "DRAFT", crop_marks: true, bleed: 9},
     background: {background: IMAGE}}.each do |kind, options|
      streamed = streamed(**options) { statement(_1) }

      assert_nil Gamba::PdfCheck.invalidity(streamed), kind
      assert_empty Gamba::PdfCheck.page_differences(Gamba.document(**options) { statement(_1) }.to_s, streamed), kind
    end
  end

  def test_a_streamed_pdf_a_document_is_valid_pdf_a
    skip "veraPDF is not installed" unless system("verapdf", "--version", out: File::NULL, err: File::NULL)

    assert_nil Gamba::PdfCheck.pdf_a_failure(streamed(pdf_a: true, lang: "en", info: {Title: "Statement"}) { statement(_1) })
  end

  def test_each_page_is_written_once_the_next_one_starts
    recorder = Recorder.new
    written_before = []
    Gamba.document(to: recorder) do |document|
      document.register_font "DejaVuSans", normal: FONT
      document.style :default, font: "DejaVuSans"
      3.times do |page|
        document.text "Alice writes page #{page + 1} to example.com"
        written_before << recorder.bytes.scan("/FlateDecode").size
        document.page_break
      end
    end

    assert_equal [0, 1, 2], written_before
    assert recorder.bytes.start_with?("%PDF-1.5\n")
    assert_equal 4, Gamba.page_count(recorder.bytes)
  end

  def test_the_same_document_gives_the_same_bytes
    assert_equal streamed { statement(_1) }, streamed { statement(_1) }
    assert_equal streamed(pdf_a: true, lang: "en") { statement(_1) }, streamed(pdf_a: true, lang: "en") { statement(_1) }
  end

  def test_repeaters_declared_before_a_page_is_written_draw_on_it
    build = lambda do |document|
      document.prawn.repeat(:odd) { document.prawn.draw_text "Odd page", at: [0, -12] }
      document.prawn.repeat(:all, dynamic: true) { document.prawn.draw_text "Page #{document.prawn.page_number}", at: [200, -12] }
      4.times { document.text "Alice, chapter #{_1 + 1}" and document.page_break }
    end

    assert_empty Gamba::PdfCheck.page_differences(Gamba.document { build.call(_1) }.to_s, streamed { build.call(_1) })
  end

  def test_a_file_appears_once_the_document_is_closed
    Dir.mktmpdir do |directory|
      path = File.join(directory, "statement.pdf")
      document = Gamba.document(to: Pathname(path))
      document.text "Alice"
      document.page_break
      document.text "Bob"

      refute File.exist?(path)
      document.close
      assert_equal 2, Gamba.page_count(File.binread(path))
      assert_equal [File.basename(path)], Dir.children(directory)
    end
  end

  def test_a_document_that_raises_leaves_the_file_already_there
    Dir.mktmpdir do |directory|
      path = File.join(directory, "statement.pdf")
      File.write(path, "the previous statement")

      assert_raises(KeyError) do
        Gamba.document(to: path) do |document|
          document.text "Alice"
          document.page_break
          {}.fetch(:total)
        end
      end
      assert_equal "the previous statement", File.read(path)
      assert_equal [File.basename(path)], Dir.children(directory)
    end
  end

  def test_a_page_total_is_drawn_once_known_in_a_form_the_page_shows
    pdf = streamed { statement(_1) }

    assert_equal ["Odd page 1 of 3", "Page 1 of 3"], Gamba::PdfCheck.text_lines(pdf).first.values_at(0, -1)
    assert_equal ["Even page", "Page 2 of 3"], Gamba::PdfCheck.text_lines(pdf)[1].values_at(0, -1)
  end

  def test_what_needs_the_whole_document_is_refused
    assert_includes refusal { Gamba.document(to: StringIO.new, pdf: :ua, lang: "en", info: {Title: "T"}) }, "a tagged PDF"
    assert_includes refusal(to: StringIO.new) { _1.prawn.encrypt_document(user_password: "alice") }, "encrypt_document cannot be used"
    assert_includes refusal(to: StringIO.new) { _1.sign(certificate: nil) }, "sign cannot be used"
    assert_includes refusal(to: StringIO.new) { _1.prawn.number_pages("<page>", at: [0, 0]) }, "number_pages cannot be used"
    assert_includes refusal(to: StringIO.new) { _1.to_s }, "render cannot be used"
    assert_includes refusal(to: StringIO.new) { _1.write(StringIO.new) }, "write cannot be used"
    assert_includes refusal { Gamba.document(to: StringIO.new, debug: true) }, "debug: true draws over every page"
  end

  # The many pieces go only where they are appended: an object answering write alone, which may keep only the last
  # one, is refused, as a file name it does not give.
  def test_to_takes_what_appends_the_pieces
    store = Struct.new(:blob) { def write(bytes) = (self.blob = bytes).bytesize }.new

    assert_includes refusal { Gamba.document(to: store) }, "to: takes a file name or an IO, anything that appends"
    Dir.mktmpdir do |directory|
      path = File.join(directory, "hello.pdf")
      Gamba.document(to: Pathname(path)) { _1.text "Hello" }

      assert_equal Gamba.document { _1.text "Hello" }.to_s, File.binread(path)
    end
  end

  def test_a_written_page_cannot_be_drawn_on_again
    {"go_to_page goes back to page 1" => ->(prawn) { prawn.go_to_page(1) },
     "delete_page deletes page 1" => ->(prawn) { prawn.delete_page(0) },
     "a repeater declared now reaches page 1" => ->(prawn) { prawn.repeat(:all) { prawn.text "Header" } },
     "go_to_page goes back to page 2" => ->(prawn) { prawn.float { prawn.start_new_page } }}.each do |message, action|
      error = assert_raises(Prawn::Errors::PageWritten) do
        Gamba.document(to: StringIO.new) do |document|
          document.text "Alice" and document.page_break and document.text "Bob"
          action.call(document.prawn)
        end
      end
      assert_includes error.message, "#{message}, which is written already", message
    end
  end

  # Every IO answers to_path from Ruby 3.2, and a Tempfile does too: each is written to, never taken for a file name.
  def test_an_io_is_written_to_whatever_its_path
    expected = streamed { _1.text "Hello" }
    Dir.mktmpdir do |directory|
      Tempfile.create("hello", directory) do |tempfile|
        Gamba.document(to: tempfile.binmode) { _1.text "Hello" }
        tempfile.flush
        assert_equal expected, File.binread(tempfile.path)
      end
      File.open(File.join(directory, "file.pdf"), "wb") { |file| Gamba.document(to: file) { _1.text "Hello" } }
      assert_equal expected, File.binread(File.join(directory, "file.pdf"))
      Gamba.document(to: Pathname(File.join(directory, "pathname.pdf"))) { _1.text "Hello" }
      assert_equal expected, File.binread(File.join(directory, "pathname.pdf"))

      reader, writer = IO.pipe
      reading = Thread.new { reader.binmode.read }
      Gamba.document(to: writer.binmode) { _1.text "Hello" }
      writer.close
      assert_equal expected, reading.value

      script = 'require "gamba"; Gamba.document(to: $stdout.binmode) { _1.text "Hello" }'
      output, status = Open3.capture2(RbConfig.ruby, "-I", File.join(Oracle::ROOT, "lib"), "-e", script, chdir: directory, binmode: true)
      assert status.success?
      assert_equal expected, output
      assert_equal %w[file.pdf pathname.pdf], Dir.children(directory).sort
    end
  end

  def test_a_block_left_early_or_a_close_that_raises_leaves_no_file
    leaving = {
      "an error at close" => ->(path) { Gamba.document(to: path) { |document| document.text "Alice" and document.stack(height: 5000, keep_with_next: true) { _1.text "Bob" } } },
      "break" => ->(path) { [1].each { Gamba.document(to: path) { |document| document.text "Alice" and document.page_break and break } } },
      "throw" => ->(path) { catch(:done) { Gamba.document(to: path) { |document| document.text "Alice" and document.page_break and throw :done } } },
      "abandon" => ->(path) { Gamba.document(to: path).tap { _1.text "Alice" and _1.page_break }.abandon }
    }
    leaving.each do |how, leave|
      Dir.mktmpdir do |directory|
        path = File.join(directory, "statement.pdf")
        File.write(path, "the previous statement")
        begin
          leave.call(path)
        rescue Prawn::Errors::CannotFit
          nil
        end

        assert_equal "the previous statement", File.read(path), how
        assert_equal [File.basename(path)], Dir.children(directory), how
      end
    end
    assert_includes refusal { Gamba.document.abandon }, "the document is not being written"
  end

  # Render draws repeaters within the margin box: a page that breaks within other bounds, or in another font, writes
  # them where and as render does.
  def test_repeaters_draw_as_render_draws_them_whatever_the_page_broke_in
    long = "Alice writes to example.com about Post number one. " * 60
    {
      "a bounding box" => ->(prawn) { prawn.bounding_box([150, prawn.cursor], width: 200) { prawn.text long } },
      "a column box" => ->(prawn) { prawn.column_box([0, prawn.cursor], columns: 2, width: prawn.bounds.width) { prawn.text long * 2 } },
      "a font block" => ->(prawn) { prawn.font("Courier") { prawn.text long } }
    }.each do |what, flow|
      build = lambda do |document|
        prawn = document.prawn
        prawn.repeat(:all, dynamic: true) { prawn.draw_text "Page #{prawn.page_number}", at: [0, 0] }
        document.text "Before"
        flow.call(prawn)
      end

      assert_empty Gamba::PdfCheck.page_differences(Gamba.document { build.call(_1) }.to_s, streamed { build.call(_1) }), what
    end
  end

  def test_a_document_not_given_to_cannot_be_closed
    assert_includes refusal { Gamba.document.close }, "the document is not being written"
    assert_includes refusal { Gamba.document(to: StringIO.new) { _1.text "Alice" }.close }, "the document is closed already"
    assert_includes refusal { Gamba.document(to: 42) }, "to: takes a file name or an IO"
  end

  def test_the_catalog_states_a_version_the_header_could_not
    objects = []
    root = Gamba::PDF::Core::Reference.new(1, {Type: :Catalog}).tap { objects << _1 }
    info = Gamba::PDF::Core::Reference.new(2, {Producer: "Gamba"}).tap { objects << _1 }
    writer = Gamba::PDF::Core::Writer.new(objects:, root:, info:, version: 1.5, streaming: true)
    io = StringIO.new(+"".b)
    writer.start(io)
    writer.finish(version: 1.7)

    assert io.string.start_with?("%PDF-1.5\n")
    Tempfile.create(["version", ".pdf"]) do |file|
      file.binmode
      file.write(io.string)
      file.flush
      assert_match(%r{/Version /1\.7}, Open3.capture2("mutool", "show", file.path, "trailer/Root").first)
    end
  end

  private

  def streamed(**options, &)
    recorder = Recorder.new
    Gamba.document(to: recorder, **options, &)
    recorder.bytes
  end

  def refusal(**options, &block)
    assert_raises(ArgumentError) { block.arity.zero? ? yield : Gamba.document(**options, &block) }.message
  end

  # Pages written as they end: a header reading the total on odd pages, a footer reading it on every page, images, a
  # decorated stack across pages, coloured text, a heading.
  def statement(document)
    document.register_font "DejaVuSans", normal: FONT, bold: BOLD_FONT
    document.style :default, font: "DejaVuSans", size: 9
    document.header { |header, page| header.text page.number.odd? ? "Odd page #{page.number} of #{page.total}" : "Even page", color: "336699" }
    document.footer { |footer, page| footer.text "Page #{page.number} of #{page.total}", align: :right, size: 8 }
    document.image IMAGE, width: 100
    3.times do |chapter|
      document.text "Statement for alice@example.com, part #{chapter + 1}", weight: :bold, size: 12, role: :h1
      document.stack(background: "EEEEFF", padding: 6) do |stack|
        50.times { |line| stack.text "Order #{(chapter * 50) + line} for Post #{line}", color: line.even? ? "AA0000" : "000000" }
      end
      document.image IMAGE, width: 50 if chapter.odd?
    end
  end
end
