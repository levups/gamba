# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/pdf_objects"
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
    error = assert_raises(Prawn::Errors::PageWritten) do
      Gamba.document(to: StringIO.new) { |document| document.text "Alice" and document.page_break and document.prawn.go_to_page(-1) }
    end
    assert_includes error.message, "go_to_page goes back to page 1, which is written already"
  end

  # A band reading the total while it is measured, as a table's block does, waits for it as one reading it in its
  # block; a form field drawn once the total is known names the page it is on.
  def test_a_band_reading_the_total_while_measured_and_its_fields_are_drawn_as_render_draws_them
    build = lambda do |document|
      document.footer do |footer, page|
        footer.table([{label: "Page", value: page.number.to_s}]) { |table| table.row(0).font_style = :bold if page.number == page.total }
        footer.text_field "initials#{page.number}", width: 60, height: 14
      end
      2.times { |index| document.text "Alice #{index}" and document.page_break }
      document.text "Bob"
    end
    built = Gamba.document { build.call(_1) }.to_s
    pdf = streamed { build.call(_1) }

    assert_empty Gamba::PdfCheck.page_differences(built, pdf)
    reader = PDF::Core::Reader.new(pdf)
    reader.pages.each do |reference, page|
      Array(reader.resolve(page[:Annots])).each { assert_equal reference, reader.resolve(_1)[:P] }
    end
  end

  # A band drawn once the total is known links from the page it is on, as render's does.
  def test_a_band_reading_the_total_links_from_each_page
    build = lambda do |document|
      document.footer { |footer, page| footer.text [{text: "example.com", link: "https://example.com/#{page.number}"}, {text: " page #{page.number} of #{page.total}"}] }
      3.times { |index| document.text "Alice #{index}" and document.page_break }
      document.text "Bob"
    end
    links = lambda do |pdf|
      reader = PDF::Core::Reader.new(pdf)
      reader.pages.map { |_, page| Array(reader.resolve(page[:Annots])).map { reader.resolve(reader.resolve(_1)[:A])[:URI].to_s } }
    end

    assert_equal (1..4).map { ["https://example.com/#{_1}"] }, links.call(Gamba.document { build.call(_1) }.to_s)
    assert_equal (1..4).map { ["https://example.com/#{_1}"] }, links.call(streamed { build.call(_1) })
  end

  # A band reads the total however its block asks for it, and the pages left once a trailing one is deleted are all
  # written already.
  def test_a_band_reading_the_total_is_drawn_once_known_however_it_reads_it
    {
      "page.total" => ->(document) { document.footer { |footer, page| footer.text "Page #{page.number} of #{page.total}" } },
      "a pattern" => lambda do |document|
        document.footer do |footer, page|
          page => {number:, total:}
          footer.text "Page #{number} of #{total}"
        end
      end,
      "to_h" => ->(document) { document.footer { |footer, page| footer.text "Page #{page.to_h[:number]} of #{page.to_h[:total]}" } }
    }.each do |how, footer|
      build = lambda do |document|
        footer.call(document)
        3.times { |index| document.text "Alice #{index}" and document.page_break }
        document.prawn.delete_page(-1)
      end

      assert_empty Gamba::PdfCheck.page_differences(Gamba.document { build.call(_1) }.to_s, streamed { build.call(_1) }), how
    end
  end

  # A mask is a form of its own inside the band's: what the band draws after it stays in the band's form.
  def test_a_band_reading_the_total_keeps_what_it_draws_after_a_mask
    build = lambda do |document|
      document.footer do |footer, page|
        footer.svg %(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><defs><mask id="m"><rect width="#{page.number}" height="10" fill="white"/></mask></defs><rect width="10" height="10" fill="red" mask="url(#m)"/></svg>), width: 10
        footer.text "Page #{page.number} of #{page.total}"
      end
      3.times { |index| document.text "Alice #{index}" and document.page_break }
      document.prawn.delete_page(-1)
    end
    built = Gamba.document { build.call(_1) }.to_s

    assert_equal 3, Gamba::PdfCheck.text_layout(built).size
    assert_empty Gamba::PdfCheck.page_differences(built, streamed { build.call(_1) })
  end

  # The same soft mask drawn on every page by a header or a footer, a mask or a clip path of text, is named in the
  # resources of each page that draws it, built or streamed: MuPDF and Poppler reported the later pages broken and
  # drew them without the mask.
  def test_the_same_mask_on_every_page_is_named_on_each_page
    {
      "mask" => %(<defs><mask id="m"><rect width="5" height="10" fill="white"/></mask></defs><rect width="10" height="10" fill="red" mask="url(#m)"/>),
      "clip path of text" => %(<defs><clipPath id="c"><text x="0" y="9" font-size="10">A</text></clipPath></defs><rect width="10" height="10" fill="red" clip-path="url(#c)"/>)
    }.each do |masked, shapes|
      svg = %(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">#{shapes}</svg>)
      {
        "header" => ->(document) { document.header { |header, _page| header.svg svg, width: 10 } },
        "footer reading the total" => lambda do |document|
          document.footer do |footer, page|
            footer.svg svg, width: 10
            footer.text "Page #{page.number} of #{page.total}"
          end
        end
      }.each do |band, declare|
        build = lambda do |document|
          declare.call(document)
          3.times { |index| document.text "Alice #{index}" and document.page_break }
          document.prawn.delete_page(-1)
        end
        built = Gamba.document { build.call(_1) }.to_s
        written = streamed { build.call(_1) }

        {"built" => built, "streamed" => written}.each do |how, pdf|
          assert_equal Array.new(3, {"/GS1" => true}), ext_gstates_set(pdf), "#{masked} in a #{band}, #{how}"
          assert_equal 3, Gamba::PdfCheck.text_layout(pdf).size, "#{masked} in a #{band}, #{how}"
        end
        assert_empty Gamba::PdfCheck.page_differences(built, written), "#{masked} in a #{band}"
      end
    end
  end

  # Two masks of the same bytes, each nesting another mask, drawn on one page before and after another page is added,
  # each keep their own ExtGState: those bytes name the nested masks by names of each one's own resources.
  def test_masks_of_the_same_bytes_drawn_on_a_page_again_keep_their_own_nested_masks
    nested = lambda do |width|
      %(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><defs><mask id="inner"><rect width="#{width}" height="10" fill="white"/></mask><mask id="outer"><rect width="10" height="10" fill="white" mask="url(#inner)"/></mask></defs><rect width="10" height="10" fill="red" mask="url(#outer)"/></svg>)
    end
    pdf = Gamba.document do |document|
      document.prawn.svg nested.call(2), at: [0, 700], width: 50
      document.prawn.start_new_page
      document.prawn.go_to_page(1)
      document.prawn.svg nested.call(8), at: [0, 700], width: 50
    end.to_s

    assert_equal [{"/GS1" => true, "/GS2" => true}, {}], ext_gstates_set(pdf)
  end

  # A trailing page deleted inside a block, or before a setting changes, is no written page: the block ends as built.
  def test_a_page_deleted_after_a_written_one_takes_what_closes_a_block
    {
      "transparent" => lambda do |prawn|
        prawn.transparent(0.5) do
          prawn.start_new_page
          prawn.delete_page(-1)
        end
      end,
      "character_spacing" => lambda do |prawn|
        prawn.character_spacing(1) do
          prawn.start_new_page
          prawn.delete_page(-1)
          prawn.start_new_page
          prawn.text "Bob"
        end
      end,
      "rotate" => lambda do |prawn|
        prawn.rotate(10) do
          prawn.start_new_page
          prawn.delete_page(-1)
        end
      end,
      "fill_color" => lambda do |prawn|
        prawn.start_new_page
        prawn.delete_page(-1)
        prawn.fill_color "ff0000"
      end
    }.each do |how, step|
      build = lambda do |document|
        document.text "Alice"
        step.call(document.prawn)
      end

      assert_empty Gamba::PdfCheck.page_differences(Gamba.document { build.call(_1) }.to_s, streamed { build.call(_1) }), how
    end
  end

  # Every IO answers to_path from Ruby 3.2, and a Tempfile does too: each is written to, never taken for a file name.
  def test_an_io_is_written_to_whatever_its_path
    expected = streamed { _1.text "Hello" }
    Dir.mktmpdir do |directory|
      Tempfile.create("hello", directory) do |tempfile|
        Gamba.document(to: tempfile.binmode) { _1.text "Hello" }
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

  # A file that is not a regular one with a single name, or one whose directory takes no new file, is written in place
  # as write writes it; a file replaced is built unreadable to others, and its temporary name fits any file name.
  def test_a_file_name_is_written_as_write_writes_it
    hello = streamed { _1.text "Hello" }
    Dir.mktmpdir do |directory|
      fifo = File.join(directory, "fifo")
      File.mkfifo(fifo)
      reading = Thread.new { File.binread(fifo) }
      Gamba.document(to: fifo) { _1.text "Hello" }
      assert_equal hello, reading.value
      assert_equal "fifo", File.ftype(fifo)
      Gamba.document(to: File::NULL) { _1.text "Hello" }

      target = File.join(directory, "target.pdf")
      File.write(target, "old")
      File.link(target, File.join(directory, "hard.pdf"))
      Gamba.document(to: target) { _1.text "Hello" }
      assert_equal hello, File.binread(File.join(directory, "hard.pdf"))

      dangling = File.join(directory, "dangling.pdf")
      File.symlink(File.join(directory, "missing.pdf"), dangling)
      Gamba.document(to: dangling) { _1.text "Hello" }
      assert File.symlink?(dangling)
      assert_equal hello, File.binread(File.join(directory, "missing.pdf"))

      long = File.join(directory, "#{"a" * 240}.pdf")
      Gamba.document(to: long) { _1.text "Hello" }
      assert_equal hello, File.binread(long)

      secret = File.join(directory, "secret.pdf")
      File.write(secret, "old")
      File.chmod(0o600, secret)
      before = Dir.children(directory)
      modes = nil
      Gamba.document(to: secret) do |document|
        document.text "Hello"
        modes = (Dir.children(directory) - before).map { File.stat(File.join(directory, _1)).mode & 0o777 }
      end
      assert_equal [0o600], modes
      assert_equal 0o600, File.stat(secret).mode & 0o777
      setuid = File.join(directory, "setuid.pdf")
      File.write(setuid, "old")
      File.chmod(0o4755, setuid)
      Gamba.document(to: setuid) { _1.text "Hello" }
      assert_equal 0o4755, File.stat(setuid).mode & 0o7777
      File.delete(setuid)
      other_group = Process.groups.find { _1 != File.stat(secret).gid }
      if other_group
        File.chown(nil, other_group, secret)
        Gamba.document(to: secret) { _1.text "Hello" }
        assert_equal other_group, File.stat(secret).gid
        assert_equal hello, File.binread(secret)
        # A file system that takes no group change gets the file copied in place at close, keeping its own mode, and
        # leaves no temporary file; into the file the document began with only, never a link put in its place since.
        File.chmod(0o640, secret)
        before = Dir.children(directory).sort
        victim = File.join(directory, "victim.txt")
        begin
          File.alias_method(:gamba_chown, :chown)
          File.define_method(:chown) { |*| raise Errno::ENOTSUP }
          assert_raises(KeyError) { Gamba.document(to: secret) { |document| document.text "Alice" and {}.fetch(:total) } }
          assert_equal hello, File.binread(secret)
          File.write(secret, "old")
          Gamba.document(to: secret) { _1.text "Hello" }
          assert_equal 0o640, File.stat(secret).mode & 0o777
          assert_equal other_group, File.stat(secret).gid
          assert_equal hello, File.binread(secret)
          assert_equal before, Dir.children(directory).sort

          File.write(victim, "victim")
          assert_raises(Errno::ELOOP, IOError) do
            Gamba.document(to: secret) do |document|
              document.text "Hello"
              File.rename(secret, "#{secret}.moved")
              File.symlink(victim, secret)
            end
          end
          assert_equal "victim", File.read(victim)
          File.delete(secret)
          File.rename("#{secret}.moved", secret)

          # A file deleted meanwhile is made anew, with the mode it had.
          Gamba.document(to: secret) { |document| document.text "Hello" and File.delete(secret) }
          assert_equal 0o640, File.stat(secret).mode & 0o777
          assert_equal hello, File.binread(secret)

          # A document whose temporary file is removed meanwhile leaves the file as it was.
          File.write(secret, "old")
          File.chown(nil, other_group, secret)
          assert_raises(Errno::ENOENT) do
            Gamba.document(to: secret) do |document|
              document.text "Hello"
              Dir.glob(File.join(directory, ".gamba.*.tmp")).each { File.delete(_1) }
            end
          end
          assert_equal "old", File.read(secret)
          File.write(secret, hello)
          File.delete(victim)
          assert_equal before, Dir.children(directory).sort
        ensure
          File.alias_method(:chown, :gamba_chown)
          File.remove_method(:gamba_chown)
        end
      end

      read_only = File.join(directory, "read-only.pdf")
      File.write(read_only, "old")
      File.chmod(0o444, read_only)
      unless Process.uid.zero?
        assert_raises(Errno::EACCES) { Gamba.document(to: read_only) { _1.text "Hello" } }
        assert_equal "old", File.read(read_only)
      end
    end
  end

  # An option refused after to:, or a file that cannot be closed, leaves no temporary file, and the first error stands.
  def test_no_temporary_file_is_left_behind_whatever_raises
    Dir.mktmpdir do |directory|
      path = File.join(directory, "statement.pdf")
      assert_raises(ArgumentError) { Gamba.document(to: path, fallback_fonts: [42]) }
      assert_empty Dir.children(directory)

      error = assert_raises(KeyError) do
        Gamba.document(to: path) do |document|
          document.text "Alice"
          document.prawn.instance_variable_get(:@gamba_stream).file.file.define_singleton_method(:close) { raise Errno::ENOSPC }
          {}.fetch(:total)
        end
      end
      assert_includes error.message, "total"
      assert_empty Dir.children(directory)
    end
  end

  # The temporary file is created readable by its owner only, never opened to others for a moment, whatever the umask:
  # another user could keep it open and read the document as it is written. The file renamed gets the umask's mode.
  def test_the_temporary_file_is_created_readable_by_its_owner_only
    created = []
    open = File.method(:open)
    File.define_singleton_method(:open) do |name, *arguments, **options, &block|
      created << arguments[1] if name.to_s.end_with?(".tmp")
      open.call(name, *arguments, **options, &block)
    end
    Dir.mktmpdir do |directory|
      path = File.join(directory, "statement.pdf")
      Gamba.document(to: path) { _1.text "Hello" }
      assert_equal 0o666 & ~File.umask, File.stat(path).mode & 0o777
    end
    assert_equal [0o600], created
  ensure
    File.singleton_class.remove_method(:open)
  end

  # A new file's mode is read where it is written: no temporary directory is needed, and none is left behind.
  def test_a_new_file_needs_no_temporary_directory
    Dir.mktmpdir do |directory|
      path = File.join(directory, "statement.pdf")
      tmpdir = Dir.method(:tmpdir)
      Dir.define_singleton_method(:tmpdir) { raise ArgumentError, "could not find a temporary directory" }
      begin
        Gamba.document(to: path) { _1.text "Hello" }
      ensure
        Dir.define_singleton_method(:tmpdir, tmpdir)
      end
      assert_equal ["statement.pdf"], Dir.children(directory)
      assert_equal 0o666 & ~File.umask, File.stat(path).mode & 0o777
    end
  end

  # A relative file name names the file in the directory the document began in; a path rename cannot replace (a
  # mount point) gets the file copied in place.
  def test_a_file_name_is_the_one_given_when_the_document_began
    hello = streamed { _1.text "Hello" }
    Dir.mktmpdir do |directory|
      first = File.join(directory, "first")
      second = File.join(directory, "second")
      Dir.mkdir(first)
      Dir.mkdir(second)
      document = Dir.chdir(first) { Gamba.document(to: "out.pdf").tap { _1.text "Hello" } }
      Dir.chdir(second) { document.close }
      assert_equal hello, File.binread(File.join(first, "out.pdf"))
      assert_equal ["out.pdf"], Dir.children(first)

      mounted = File.join(directory, "mounted.pdf")
      File.write(mounted, "old")
      document = Gamba.document(to: mounted).tap { _1.text "Hello" }
      File.singleton_class.alias_method(:gamba_rename, :rename)
      File.define_singleton_method(:rename) { |*| raise Errno::EBUSY }
      begin
        document.close
      ensure
        File.singleton_class.alias_method(:rename, :gamba_rename)
        File.singleton_class.remove_method(:gamba_rename)
      end
      assert_equal hello, File.binread(mounted)
      assert_equal %w[first mounted.pdf second], Dir.children(directory).sort
    end
  end

  # A block may close or abandon its document itself; nothing is drawn on it after.
  def test_a_block_closing_or_abandoning_its_document_is_left_as_it_did
    Dir.mktmpdir do |directory|
      path = File.join(directory, "statement.pdf")
      Gamba.document(to: path) { |document| document.text "Hello" and document.close }
      assert_equal 1, Gamba.page_count(File.binread(path))
      File.delete(path)
      document = Gamba.document(to: path) { |inside| inside.text "Hello" and inside.abandon }
      assert_empty Dir.children(directory)
      assert_includes refusal { document.close }, "the document was abandoned"
      assert_includes refusal { document.text "Bob" }, "the document was abandoned"
      Gamba.document(to: path) { |inside| inside.text "Heading", keep_with_next: true and inside.abandon }
      assert_empty Dir.children(directory)
      closed = Gamba.document(to: StringIO.new) { _1.text "Alice" }
      assert_includes refusal { closed.text "Bob after close" }, "the document is closed already"
      assert_includes refusal { closed.page_break }, "the document is closed already"
      error = begin
        raise KeyError, "unrelated"
      rescue KeyError
        assert_raises(ArgumentError) { closed.prawn.draw_text "note", at: [0, 0] }
      end
      assert_includes error.message, "the document is closed already"

      # A file name is taken as write takes it: ~ is no home directory.
      Dir.chdir(directory) { Gamba.document(to: "~draft.pdf") { _1.text "Hello" } }
      assert_equal 1, Gamba.page_count(File.binread(File.join(directory, "~draft.pdf")))
    end
  end

  # An image written goes with its pixels; drawn again, it is the same image.
  def test_an_image_written_lets_its_pixels_go
    build = lambda do |document|
      document.image IMAGE, width: 100
      document.page_break
      document.image IMAGE, width: 50
    end
    registry = nil
    pdf = streamed do |document|
      build.call(document)
      registry = document.prawn.__send__(:image_registry)
    end

    assert_empty Gamba::PdfCheck.page_differences(Gamba.document { build.call(_1) }.to_s, pdf)
    assert_nil registry.values.first[:info].instance_variable_get(:@compressed_data)
  end

  # Render draws repeaters within the margin box: a page that breaks within other bounds, or in another font, writes
  # them where and as render does.
  def test_repeaters_draw_as_render_draws_them_whatever_the_page_broke_in
    long = "Alice writes to example.com about Post number one. " * 60
    differences = {
      "a bounding box" => ->(prawn) { prawn.bounding_box([150, prawn.cursor], width: 200) { prawn.text long } },
      "a column box" => ->(prawn) { prawn.column_box([0, prawn.cursor], columns: 2, width: prawn.bounds.width) { prawn.text long * 2 } },
      "a font block" => ->(prawn) { prawn.font("Courier") { prawn.text long } },
      "an indent" => ->(prawn) { prawn.indent(100, 50) { prawn.text long * 4 } },
      "character spacing" => ->(prawn) { prawn.character_spacing(3) { prawn.text long * 4 } },
      "word spacing" => ->(prawn) { prawn.word_spacing(6) { prawn.text long * 4 } },
      "horizontal scaling" => ->(prawn) { prawn.horizontal_text_scaling(150) { prawn.text long * 4 } },
      "a rise" => ->(prawn) { prawn.rise(4) { prawn.text long * 4 } },
      "a rendering mode" => ->(prawn) { prawn.text_rendering_mode(:stroke) { prawn.text long * 4 } },
      "transparency" => ->(prawn) { prawn.transparent(0.5) { prawn.text long * 4 } },
      "a rotation" => ->(prawn) { prawn.rotate(5, origin: [0, 0]) { prawn.text long * 4 } }
    }.to_h do |what, flow|
      build = lambda do |document|
        prawn = document.prawn
        document.footer { |footer, page| footer.text "Alice, page #{page.number} of #{page.total}" }
        prawn.repeat(:all, dynamic: true) { prawn.draw_text "Page #{prawn.page_number}", at: [0, 0] }
        prawn.repeat(:all) { prawn.draw_text "Post", at: [200, 0] }
        document.text "Before"
        flow.call(prawn)
      end

      [what, Gamba::PdfCheck.page_differences(Gamba.document { build.call(_1) }.to_s, streamed { build.call(_1) }).first]
    end
    assert_empty differences.compact
  end

  # A repeater drawing in a rotation the page broke in draws in the page's own coordinates, as render draws it, and one
  # running past the bottom of a page it writes is refused rather than writing the next page early.
  def test_repeaters_draw_in_the_pages_coordinates_and_stay_on_their_page
    long = "Alice writes to example.com about Post number one. " * 240
    build = lambda do |document|
      prawn = document.prawn
      prawn.repeat(:all, dynamic: true) { prawn.fill_gradient(from: [0, 0], to: [200, 0], stops: %w[FF0000 0000FF]) and prawn.fill_rectangle([0, 20], 200, 20) }
      document.text "Before"
      prawn.rotate(30, origin: [0, 0]) { prawn.text long }
    end
    assert_empty Gamba::PdfCheck.page_differences(Gamba.document { build.call(_1) }.to_s, streamed { build.call(_1) })

    message = refusal do
      Gamba.document(to: StringIO.new) do |document|
        document.prawn.repeat(:all, dynamic: true) { document.prawn.move_cursor_to(5) and document.prawn.text "Alice footer\nsecond line" }
        3.times { |index| document.text "Alice #{index}" and document.page_break }
      end
    end
    assert_includes message, "a repeater runs past the bottom of page 1"
    message = refusal do
      Gamba.document(to: StringIO.new) do |document|
        prawn = document.prawn
        prawn.repeat(:all, dynamic: true) { prawn.column_box([0, 30], columns: 2, width: 200, height: 20) { prawn.text "Alice " * 60 } }
        document.text "Alice" and document.page_break and document.text "Bob"
      end
    end
    assert_includes message, "a repeater runs past the bottom of page 1 onto a new page"
    message = refusal do
      Gamba.document(to: StringIO.new) do |document|
        prawn = document.prawn
        prawn.repeat(->(number) { number == 2 }, dynamic: true) { prawn.move_cursor_to(5) and prawn.text "Footer\nsecond\nthird" }
        document.text "Alice" and document.page_break and document.text "Bob"
      end
    end
    assert_includes message, "a repeater runs past the bottom of page 2 onto a new page"

    # A page that fails to be written, its error rescued in the block, still leaves no PDF: Gamba.document says so,
    # unless the block gives up itself.
    rescuing = lambda do |document|
      document.prawn.repeat(:all, dynamic: true) { raise KeyError, "total" if document.prawn.page_number == 1 }
      document.text "Alice"
      begin
        document.page_break
      rescue KeyError
        nil
      end
    end
    Dir.mktmpdir do |directory|
      path = File.join(directory, "statement.pdf")
      File.write(path, "old")
      assert_includes refusal { Gamba.document(to: path, &rescuing) }, "the document was abandoned when writing a page failed"
      Gamba.document(to: path) do |document|
        rescuing.call(document)
        document.abandon
      end
      assert_equal "old", File.read(path)
      assert_equal ["statement.pdf"], Dir.children(directory)
    end

    # An IO failing while a page is written inside a text setting block: its error stands.
    failing = Recorder.new
    failing.define_singleton_method(:write) { |bytes| ((@writes = (@writes || 0) + 1) > 4) ? raise(Errno::EPIPE) : bytes.bytesize }
    assert_raises(Errno::EPIPE) do
      Gamba.document(to: failing) do |document|
        document.prawn.character_spacing(1) do
          10.times do
            document.prawn.text "Alice"
            document.prawn.start_new_page
          end
        end
      end
    end
  end

  # A footer drawn once the total is known is in the font its repeater draws every page in.
  def test_a_footer_reading_the_total_is_in_one_font_on_every_page
    pdf = streamed do |document|
      document.footer { |footer, page| footer.text "Page #{page.number} of #{page.total}" }
      document.prawn.font("Courier")
      3.times { |index| document.text "Alice #{index}" and document.page_break }
    end
    fonts = Gamba::PdfCheck.text_layout(pdf).map { |page| page.glyphs.find { _1.first == "P" }[1] }
    assert_equal 1, fonts.uniq.size, fonts.inspect
  end

  # A subclass keeps its own @stream and font_settings: the names of to: are Gamba's own.
  def test_a_subclass_keeps_its_own_names
    subclass = Class.new(Prawn::Document) do
      def initialize(events)
        super()
        @stream = events
      end

      def font_settings(style) = style

      def open_new_page(title)
        start_new_page
        text title
      end
    end
    document = subclass.new([:started])
    document.repeat(:all) { document.text "Alice" }
    document.text "Bob"
    assert_equal 1, Gamba.page_count(document.render)
    document.open_new_page("Chapter 2")
    assert_equal 2, Gamba.page_count(document.render)
  end

  # A repeater drawing on a page written before the last cannot know the page count: it is refused, not wrong.
  def test_a_repeater_reading_the_page_count_on_a_written_page_is_refused
    message = refusal do
      Gamba.document(to: StringIO.new) do |document|
        prawn = document.prawn
        prawn.repeat(:all, dynamic: true) { prawn.draw_text "Page #{prawn.page_number} of #{prawn.page_count}", at: [0, 0] }
        document.text "Alice" and document.page_break and document.text "Bob"
      end
    end
    assert_includes message, "a repeater reads page_count"
    document = Gamba.document(to: StringIO.new)
    document.prawn.repeat(:all, dynamic: true) { document.prawn.draw_text "of #{document.prawn.page_count}", at: [0, 0] }
    document.text "Alice"
    assert_includes refusal { document.page_break }, "a repeater reads page_count"
    assert_includes refusal { document.text "Bob" }, "the document was abandoned"
    # Through a block restoring a setting as the page break unwinds, the refusal stands.
    document = Gamba.document(to: StringIO.new)
    document.prawn.repeat(:all, dynamic: true) { document.prawn.draw_text "of #{document.prawn.page_count}", at: [0, 0] }
    assert_includes refusal { document.prawn.character_spacing(1) { document.prawn.text "Alice\n" * 200 } }, "a repeater reads page_count"
    last_page = streamed do |document|
      document.prawn.repeat(:all, dynamic: true) { document.prawn.draw_text "of #{document.prawn.page_count}", at: [0, 0] }
      document.text "Alice"
    end
    assert_includes Gamba::PdfCheck.text_lines(last_page).first, "of 1"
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

  # For each page, the ExtGState names its content, or a form it draws, sets with gs, each true when the resources of
  # that page or form hold it.
  def ext_gstates_set(pdf)
    objects = PdfObjects.new(pdf)
    objects.pages.map { |page| ext_gstates_set_in(objects, objects.value(page), objects.content(page)).to_h }
  end

  def ext_gstates_set_in(objects, holder, content)
    resources = objects.value(holder["/Resources"]) || {}
    names = (objects.value(resources["/ExtGState"]) || {}).keys
    forms = objects.value(resources["/XObject"]) || {}
    content.scan(%r{(/\S+)\s+gs\b}).flatten.uniq.map { [_1, names.include?(_1)] } +
      content.scan(%r{(/\S+)\s+Do\b}).flatten.uniq.filter_map { forms[_1] }.flat_map { |form| ext_gstates_set_in(objects, objects.value(form), objects.stream(form)) }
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
