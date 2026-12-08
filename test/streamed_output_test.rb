# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "gamba/prawn"
require "pathname"
require "rbconfig"
require "stringio"
require "tempfile"

# Gamba::Document#write and Prawn::Document#render_file write the file in pieces, each stream once compressed, never
# the whole file at once: the same bytes as to_s and render, for every kind of document. Rendering draws the footers,
# and twice draws them twice: each comparison builds the document again.
class StreamedOutputTest < Minitest::Test
  IMAGE = File.join(Oracle::ROOT, "corpus/cache/prawn/data/images/dice.png")
  FONT = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts/DejaVuSans.ttf")

  # An IO that keeps what it is given, piece by piece.
  class Recorder
    attr_reader :pieces

    def initialize
      @pieces = []
    end

    def write(bytes)
      @pieces << bytes.b
      bytes.bytesize
    end

    def bytes
      @pieces.join
    end
  end

  def setup
    skip CORPUS_MISSING_MESSAGE unless File.exist?(IMAGE)
  end

  def test_write_gives_to_s_in_pieces
    {plain: {}, tagged: {pdf: :ua, lang: "en", info: {Title: "Report"}}, pdf_a: {pdf_a: true, lang: "en"}}.each do |kind, options|
      recorder = Recorder.new
      report(**options).write(recorder)

      assert_equal report(**options).to_s, recorder.bytes, kind
      assert_operator recorder.pieces.size, :>, 3 * 3, kind
      assert_operator recorder.pieces.map { _1.scan(/^\d+ 0 obj$/).size }.max, :<=, 1, "#{kind}: one object to a piece at most"
    end
  end

  def test_an_encrypted_document_is_written_in_pieces
    recorder = Recorder.new
    encrypted = -> { report.tap { _1.prawn.encrypt_document(user_password: "alice", owner_password: "bob") } }
    encrypted.call.write(recorder)

    assert_equal encrypted.call.to_s, recorder.bytes
    with_file(recorder.bytes) { |path| assert system("qpdf", "--check", "--password=bob", path, out: File::NULL) }
  end

  def test_a_written_file_passes_qpdf
    Dir.mktmpdir do |directory|
      path = File.join(directory, "report.pdf")
      report.write(path)

      output, status = Open3.capture2e("qpdf", "--check", path)
      assert status.success?, output
      assert_includes output, "No syntax or stream encoding errors found"
    end
  end

  def test_render_file_writes_what_render_returns_repeaters_included
    build = lambda do
      Prawn::Document.new(compress: true) do
        repeat(:all) { draw_text "Header", at: [0, bounds.top] }
        3.times { |page| text "Page #{page + 1}" and image IMAGE, width: 100 and start_new_page }
      end
    end
    Dir.mktmpdir do |directory|
      path = File.join(directory, "repeated.pdf")
      build.call.render_file(path)

      assert_equal build.call.render, File.binread(path)
    end
  end

  def test_a_file_is_created_only_once_the_document_is_final
    document = report
    document.prawn.before_render { raise ArgumentError, "refused by alice" }
    Dir.mktmpdir do |directory|
      path = File.join(directory, "report.pdf")

      assert_raises(ArgumentError) { document.write(path) }
      refute File.exist?(path)
    end
  end

  def test_a_pathname_gets_the_whole_file
    Dir.mktmpdir do |directory|
      Prawn::Document.new { text "Hello" }.render_file(Pathname(File.join(directory, "prawn.pdf")))
      Gamba.document { |document| document.text "Hello" }.write(Pathname(File.join(directory, "native.pdf")))

      assert_equal Prawn::Document.new { text "Hello" }.render, File.binread(File.join(directory, "prawn.pdf"))
      assert_equal Gamba.document { |document| document.text "Hello" }.to_s, File.binread(File.join(directory, "native.pdf"))
    end
  end

  # Every IO answers to_path from Ruby 3.2, and a Tempfile does too: each is written to, never taken for a file name.
  def test_an_io_is_written_to_whatever_its_path
    hello = Gamba.document { |document| document.text "Hello" }.to_s
    Dir.mktmpdir do |directory|
      Tempfile.create("hello", directory) do |tempfile|
        tempfile.binmode
        Gamba.document { |document| document.text "Hello" }.write(tempfile)
        tempfile.flush

        assert_equal hello, File.binread(tempfile.path)
      end
      File.open(File.join(directory, "file.pdf"), "wb") { |file| Gamba.document { |document| document.text "Hello" }.write(file) }
      assert_equal hello, File.binread(File.join(directory, "file.pdf"))

      reader, writer = IO.pipe
      reading = Thread.new { reader.binmode.read }
      Gamba.document { |document| document.text "Hello" }.write(writer.binmode)
      writer.close
      assert_equal hello, reading.value

      string = StringIO.new(+"".b)
      Gamba.document { |document| document.text "Hello" }.write(string)
      assert_equal hello, string.string

      script = 'require "gamba"; Gamba.document { |document| document.text "Hello" }.write($stdout.binmode)'
      output, status = Open3.capture2(RbConfig.ruby, "-I", File.join(Oracle::ROOT, "lib"), "-e", script, chdir: directory, binmode: true)
      assert status.success?
      assert_equal hello, output
      assert_equal ["file.pdf"], Dir.children(directory)
    end
  end

  def test_render_file_returns_the_size_written
    Dir.mktmpdir do |directory|
      path = File.join(directory, "hello.pdf")

      size = Prawn::Document.new { text "Hello" }.render_file(path)

      assert_equal Prawn::Document.new { text "Hello" }.render.bytesize, size
      assert_equal size, File.size(path)
    end
  end

  def test_an_error_while_writing_leaves_an_existing_file_as_it_was
    Dir.mktmpdir do |directory|
      path = File.join(directory, "report.pdf")
      File.binwrite(path, "the previous report")

      assert_raises(PDF::Core::Errors::FailedObjectConversion) { Prawn::Document.new(info: {Custom: Object.new}) { text "Hello" }.render_file(path) }
      assert_raises(PDF::Core::Errors::FailedObjectConversion) { Gamba.document(info: {Custom: Object.new}) { _1.text "Hello" }.write(path) }
      assert_equal "the previous report", File.binread(path)
      assert_equal ["report.pdf"], Dir.children(directory)
    end
  end

  def test_a_file_keeps_its_permissions_and_its_links_and_a_new_one_takes_the_umask
    Dir.mktmpdir do |directory|
      existing = File.join(directory, "existing.pdf")
      File.binwrite(existing, "old")
      File.chmod(0o640, existing)
      link = File.join(directory, "link.pdf")
      File.symlink(existing, link)
      created = File.join(directory, "created.pdf")
      Gamba.document { |document| document.text "Hello" }.write(link)
      Gamba.document { |document| document.text "Hello" }.write(created)

      assert File.symlink?(link)
      assert_equal File.binread(created), File.binread(existing)
      assert_equal 0o640, File.stat(existing).mode & 0o777
      assert_equal 0o666 & ~File.umask, File.stat(created).mode & 0o777
    end
  end

  private

  def report(**options)
    Gamba.document(**options) do |document|
      document.register_font "DejaVuSans", normal: FONT
      document.style :default, font: "DejaVuSans"
      document.footer { |footer, page| footer.text "Page #{page.number} of #{page.total}", align: :right }
      3.times do |chapter|
        document.text "Chapter #{chapter + 1}", role: :h1
        document.image IMAGE, width: 100, alt: "Two dice"
        document.text "Alice writes to example.com. " * 40
        document.page_break
      end
    end
  end

  def with_file(bytes)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "document.pdf")
      File.binwrite(path, bytes)
      yield path
    end
  end
end
