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

  # A stream that appends what it is given, as a Rack 3 stream does, and keeps it piece by piece.
  class Recorder
    attr_reader :pieces

    def initialize
      @pieces = []
    end

    def write(bytes)
      @pieces << bytes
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

  def test_write_gives_to_s_in_pieces
    {plain: {}, tagged: {pdf: :ua, lang: "en", info: {Title: "Report"}}, pdf_a: {pdf_a: true, lang: "en"}}.each do |kind, options|
      recorder = Recorder.new
      report(**options).write(recorder)

      assert_equal [Encoding::BINARY], recorder.pieces.map(&:encoding).uniq, "#{kind}: pieces a Rack body can join"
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
    Dir.mktmpdir do |directory|
      path = File.join(directory, "report.pdf")
      File.binwrite(path, recorder.bytes)

      assert system("qpdf", "--check", "--password=bob", path, out: File::NULL)
    end
  end

  def test_a_written_file_passes_qpdf
    Dir.mktmpdir do |directory|
      path = File.join(directory, "report.pdf")
      report.write(path)

      assert_nil Oracle.invalidity(path)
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

  # The last pieces are small, and would wait in the IO's buffer: once write returns, the file is whole by its name,
  # for send_file, an upload or another process, as when to_s went out in one large write.
  def test_an_io_holds_the_whole_file_by_its_name_once_written
    Tempfile.create(["report", ".pdf"], binmode: true) do |tempfile|
      report.write(tempfile)

      assert_equal report.to_s, File.binread(tempfile.path)
    end
  end

  # Tempfile.new and a delegator around an IO answer to_path and to_io: each is an IO, written to, never by its name.
  def test_a_wrapped_io_is_written_to
    hello = Gamba.document { |document| document.text "Hello" }.to_s
    Dir.mktmpdir do |directory|
      tempfile = Tempfile.new("hello", directory, binmode: true)
      tempfile.unlink
      Gamba.document { |document| document.text "Hello" }.write(tempfile)
      tempfile.rewind

      assert_equal hello, tempfile.read
      assert_empty Dir.children(directory)
      tempfile.close
    end
    reader, writer = IO.pipe
    reading = Thread.new { reader.binmode.read }
    Gamba.document { |document| document.text "Hello" }.write(SimpleDelegator.new(writer.binmode))
    writer.close
    assert_equal hello, reading.value
  ensure
    [reader, writer].compact.each { _1.close unless _1.closed? }
  end

  # An upload answers to_io and to_path but not write: it is written by its name, as before.
  def test_an_io_wrapper_without_write_is_written_by_its_name
    upload_class = Struct.new(:tempfile) do
      def to_io = tempfile.to_io

      def to_path = tempfile.path
    end
    Tempfile.create(["upload", ".pdf"]) do |tempfile|
      Gamba.document { |document| document.text "Hello" }.write(upload_class.new(tempfile))

      assert_equal Gamba.document { |document| document.text "Hello" }.to_s, File.binread(tempfile.path)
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
      assert_raises(PDF::Core::Errors::FailedObjectConversion) { Prawn::Document.new(trailer: {Custom: Object.new}) { text "Hello" }.render_file(path) }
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

  # Every object is serialized before the first byte: a Rack stream gets an error, never the start of a PDF.
  def test_an_object_that_cannot_be_written_leaves_an_io_untouched
    {info: ->(document) { document.prawn.info[:Custom] = Object.new },
     stream: ->(document) { document.prawn.ref!({Custom: Object.new}, +"bytes") },
     stream_array: ->(document) { document.prawn.ref!([:Custom], +"bytes") },
     stream_bytes: ->(document) { document.prawn.ref!({}, [1]) }}.each do |kind, spoil|
      document = Gamba.document { _1.text "Hello" }
      spoil.call(document)
      recorder = Recorder.new

      assert_raises(PDF::Core::Errors::FailedObjectConversion, TypeError, kind.to_s) { document.write(recorder) }
      assert_empty recorder.pieces, kind
    end
  end

  # A Prawn::View or a delegator forwards public methods only; Gamba's document gets the whole file at once.
  def test_write_takes_a_view
    view = Class.new { include Prawn::View }.new.tap { _1.text "Hello" }
    recorder = Recorder.new
    Gamba::Document.new(view).write(recorder)

    assert_equal Gamba::Document.new(Class.new { include Prawn::View }.new.tap { _1.text "Hello" }).to_s, recorder.bytes
  end

  # A forwarder may answer for private methods too, yet call public ones only.
  def test_write_takes_a_forwarder_answering_for_private_methods
    forwarder_class = Class.new(BasicObject) do
      define_method(:initialize) { |document| @document = document }
      define_method(:respond_to?) { |name, include_all = false| @document.respond_to?(name, include_all) }
      define_method(:method_missing) do |name, *arguments, &block|
        ::Kernel.raise ::NoMethodError, "undefined method '#{name}'" unless @document.respond_to?(name)

        @document.public_send(name, *arguments, &block)
      end
    end
    recorder = Recorder.new
    Gamba::Document.new(forwarder_class.new(Prawn::Document.new { text "Hello" })).write(recorder)

    assert_equal Prawn::Document.new { text "Hello" }.render, recorder.bytes
  end

  # A view's own render is what to_s gives, and what write writes to a file name too.
  def test_write_to_a_file_goes_through_the_render_of_a_view
    view_class = Class.new do
      include Prawn::View

      def render(*arguments)
        document.draw_text "Stamped", at: [0, 0]
        document.render(*arguments)
      end
    end
    Dir.mktmpdir do |directory|
      path = File.join(directory, "stamped.pdf")
      Gamba::Document.new(view_class.new.tap { _1.text "Hello" }).write(path)

      assert_equal Gamba::Document.new(view_class.new.tap { _1.text "Hello" }).to_s, File.binread(path)
    end
  end

  # A path that answers write, which may replace the file each time, is written by its name; a descriptor is no name.
  def test_a_path_answering_write_is_written_by_its_name
    Dir.mktmpdir do |directory|
      path = File.join(directory, "hello.pdf")
      Gamba.document { |document| document.text "Hello" }.write(Pathname(path))

      assert_equal Gamba.document { |document| document.text "Hello" }.to_s, File.binread(path)
      # Any other object answering write and to_path gets the whole file through its write, as before: an upload.
      upload = Struct.new(:to_path, :uploaded) { def write(bytes) = (self.uploaded = bytes).bytesize }.new(File.join(directory, "upload.pdf"))
      Gamba.document { |document| document.text "Hello" }.write(upload)

      assert_equal Gamba.document { |document| document.text "Hello" }.to_s, upload.uploaded
      refute_path_exists upload.to_path
    end
    reader, writer = IO.pipe
    assert_raises(TypeError) { Gamba.document { |document| document.text "Hello" }.write(writer.fileno) }
    assert_raises(TypeError) { Prawn::Document.new { text "Hello" }.render_file(writer.fileno) }
    refute writer.closed?
    assert_equal 1, writer.write("x")
  ensure
    [reader, writer].compact.each(&:close)
  end

  # Prawn's render_file goes through render, which a subclass may extend.
  def test_render_file_and_write_go_through_a_render_of_a_subclass
    subclass = Class.new(Prawn::Document) do
      def render(*)
        draw_text "Stamped", at: [0, 0]
        super
      end
    end
    Dir.mktmpdir do |directory|
      path = File.join(directory, "stamped.pdf")
      subclass.new { text "Hello" }.render_file(path)
      recorder = Recorder.new
      Gamba::Document.new(subclass.new { text "Hello" }).write(recorder)

      assert_equal subclass.new { text "Hello" }.render, File.binread(path)
      assert_equal subclass.new { text "Hello" }.render, recorder.bytes
    end
  end

  # Prawn's render_file renders into the file, whatever render returns: a subclass's render may return something else.
  def test_render_file_and_write_take_what_render_writes
    subclass = Class.new(Prawn::Document) do
      def render(*)
        super
        @rendered = true
      end
    end
    expected = StringIO.new(+"".b).tap { |buffer| subclass.new { text "Hello" }.render(buffer) }.string
    Dir.mktmpdir do |directory|
      path = File.join(directory, "hello.pdf")
      subclass.new { text "Hello" }.render_file(path)
      recorder = Recorder.new
      Gamba::Document.new(subclass.new { text "Hello" }).write(recorder)

      assert_equal expected, File.binread(path)
      assert_equal expected, recorder.bytes
    end
  end

  # A render taking no output, or post-processing what it returns, is what render_file and write write, as File.binwrite
  # of render did; Prawn's render_file would raise on the first and drop the processing of the second.
  def test_render_file_and_write_take_what_render_returns
    zero = Class.new(Prawn::Document) do
      def render
        draw_text "Stamped", at: [0, 0]
        super
      end
    end
    processed = Class.new(Prawn::Document) { def render(*) = super + "% processed\n" }
    [zero, processed].each do |subclass|
      Dir.mktmpdir do |directory|
        path = File.join(directory, "hello.pdf")
        subclass.new { text "Hello" }.render_file(path)
        recorder = Recorder.new
        Gamba::Document.new(subclass.new { text "Hello" }).write(recorder)

        assert_equal subclass.new { text "Hello" }.render, File.binread(path)
        assert_equal subclass.new { text "Hello" }.render, recorder.bytes
      end
    end
  end

  # An optional argument of a render is its own option, never the output: render_file and write call it as to_s does.
  def test_render_file_and_write_leave_an_option_of_render_alone
    subclass = Class.new(Prawn::Document) do
      def render(options = {})
        draw_text "Stamped", at: [0, 0] if options.fetch(:stamp, false)
        super()
      end
    end
    Dir.mktmpdir do |directory|
      path = File.join(directory, "hello.pdf")
      subclass.new { text "Hello" }.render_file(path)
      recorder = Recorder.new
      Gamba::Document.new(subclass.new { text "Hello" }).write(recorder)

      assert_equal subclass.new { text "Hello" }.render, File.binread(path)
      assert_equal subclass.new { text "Hello" }.render, recorder.bytes
    end
  end

  # A render wrapping the PDF, a printer's job header before it, has the String it returns written whole, as to_s gives.
  def test_render_file_and_write_take_the_string_render_wraps
    subclass = Class.new(Prawn::Document) { def render(*) = "\e%-12345X@PJL ENTER LANGUAGE = PDF\n".b + super }
    Dir.mktmpdir do |directory|
      path = File.join(directory, "hello.pdf")
      subclass.new { text "Hello" }.render_file(path)
      recorder = Recorder.new
      Gamba::Document.new(subclass.new { text "Hello" }).write(recorder)

      assert_equal subclass.new { text "Hello" }.render, File.binread(path)
      assert_equal subclass.new { text "Hello" }.render, recorder.bytes
    end
  end

  # An object answering write alone may keep only what it was given last, as a store does: it gets the whole file at once.
  def test_write_gives_an_object_answering_write_alone_the_whole_file_at_once
    store = Struct.new(:blob) { def write(bytes) = (self.blob = bytes).bytesize }.new
    Gamba.document { |document| document.text "Hello" }.write(store)

    assert_equal Gamba.document { |document| document.text "Hello" }.to_s, store.blob
  end

  # The output a patched render is given is a StringIO in every way: its position, putc and string are those of the
  # document written to it.
  def test_a_patched_render_writes_to_a_whole_string_io
    subclass = Class.new(Prawn::Document) do
      def render(*arguments)
        output = arguments.first || StringIO.new(+"".b)
        super(output)
        output << "% appended at #{output.pos}\n"
        output.putc "X"
        true
      end
    end
    expected = StringIO.new(+"".b).tap { |buffer| subclass.new { text "Hello" }.render(buffer) }.string
    Dir.mktmpdir do |directory|
      path = File.join(directory, "hello.pdf")
      subclass.new { text "Hello" }.render_file(path)
      recorder = Recorder.new
      Gamba::Document.new(subclass.new { text "Hello" }).write(recorder)

      assert_match(/% appended at [1-9]\d*\nX\z/, expected)
      assert_equal expected, File.binread(path)
      assert_equal expected, recorder.bytes
    end
  end

  # A render that neither returns a PDF nor writes one to its output raises, and leaves the file as it was.
  def test_a_render_giving_no_pdf_raises
    returning_true = Class.new(Prawn::Document) { def render(output = nil) = super && true }
    returning_empty = Class.new(Prawn::Document) { def render = super && +"" }
    [returning_true, returning_empty].each do |subclass|
      Dir.mktmpdir do |directory|
        path = File.join(directory, "hello.pdf")
        File.binwrite(path, "before")

        assert_raises(TypeError) { subclass.new { text "Hello" }.render_file(path) }
        assert_raises(TypeError) { Gamba::Document.new(subclass.new { text "Hello" }).write(path) }
        assert_equal "before", File.binread(path)
      end
    end
  end

  # The pieces are the writer's own: a stream that clears what it was given, once it has it, leaves a JPEG whole in the
  # document, which writes the same file again.
  def test_a_stream_clearing_its_pieces_leaves_the_document_whole
    clearing = Class.new(Recorder) do
      def write(bytes)
        super(bytes.dup)
        bytes.clear
        bytes.bytesize
      end
    end
    jpeg = File.join(Oracle::ROOT, "corpus/cache/prawn/data/images/fractal.jpg")
    document = Gamba.document { _1.image jpeg, width: 100 }
    document.write(clearing.new)

    assert_equal Gamba.document { _1.image jpeg, width: 100 }.to_s, document.to_s
  end

  # A subclass's methods of its own do not replace what render_file does: its repeaters are drawn.
  def test_render_file_draws_repeaters_whatever_methods_a_subclass_has
    subclass = Class.new(Prawn::Document) do
      def run_repeaters = nil
      def file_output = "report.pdf"
    end
    Dir.mktmpdir do |directory|
      path = File.join(directory, "hello.pdf")
      subclass.new { repeat(:all) { draw_text "Header", at: [0, 700] } and text "Hello" }.render_file(path)

      assert_equal Prawn::Document.new { repeat(:all) { draw_text "Header", at: [0, 700] } and text "Hello" }.render, File.binread(path)
    end
  end

  # As in Prawn, render_file takes a File or a Tempfile for its path, and writes the whole file there.
  def test_render_file_writes_to_the_path_of_a_file_it_is_given
    Tempfile.create(["hello", ".pdf"]) do |tempfile|
      size = Prawn::Document.new { text "Hello" }.render_file(tempfile)

      assert_equal Prawn::Document.new { text "Hello" }.render, File.binread(tempfile.path)
      assert_equal size, File.size(tempfile.path)
    end
  end

  # A subclass may have its own method method; a plugin may patch render itself, alias and all.
  def test_render_is_found_whatever_patches_it
    subclass = Class.new(Prawn::Document) { attr_reader :method }
    assert_equal Prawn::Document.new { text "Hello" }.render, subclass.new { text "Hello" }.tap { _1.render_file(File::NULL) }.render

    Prawn::Document.class_eval do
      alias_method :render_before_stamp, :render
      define_method(:render) { |*arguments| draw_text("Stamped", at: [0, 0]) && render_before_stamp(*arguments) }
    end
    recorder = Recorder.new
    Gamba::Document.new(Prawn::Document.new { text "Hello" }).write(recorder)
    assert_equal Prawn::Document.new { text "Hello" }.render, recorder.bytes
  ensure
    Prawn::Document.class_eval do
      if method_defined?(:render_before_stamp)
        alias_method :render, :render_before_stamp
        remove_method :render_before_stamp
      end
    end
  end

  # Gamba::Document#write went through to_s, which a subclass may extend.
  def test_write_goes_through_a_to_s_of_a_subclass
    subclass = Class.new(Gamba::Document) { define_method(:to_s) { super() + "% stamped\n" } }
    recorder = Recorder.new
    subclass.new { _1.text "Hello" }.write(recorder)

    assert recorder.bytes.end_with?("%%EOF\n% stamped\n")
  end

  # A file is written in place, as File.binwrite does: a device, a pipe, a link to a file yet to be created, a long
  # name.
  def test_a_file_name_is_written_in_place
    hello = Gamba.document { |document| document.text "Hello" }.to_s
    Dir.mktmpdir do |directory|
      Gamba.document { |document| document.text "Hello" }.write(File::NULL)
      fifo = File.join(directory, "fifo")
      File.mkfifo(fifo)
      reading = Thread.new { File.binread(fifo) }
      assert_equal hello.bytesize, Prawn::Document.new { text "Hello" }.render_file(fifo)
      assert_equal hello, reading.value
      File.delete(fifo)
      target = File.join(directory, "target.pdf")
      File.symlink(target, File.join(directory, "link.pdf"))
      Gamba.document { |document| document.text "Hello" }.write(File.join(directory, "link.pdf"))
      long = File.join(directory, "#{"a" * 240}.pdf")
      Gamba.document { |document| document.text "Hello" }.write(long)

      assert_equal hello, File.binread(target)
      assert File.symlink?(File.join(directory, "link.pdf"))
      assert_equal hello, File.binread(long)
    end
  end

  def test_nil_is_no_destination
    assert_raises(TypeError) { Gamba.document { |document| document.text "Hello" }.write(nil) }
    assert_raises(TypeError) { Prawn::Document.new { text "Hello" }.render_file(nil) }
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
end
