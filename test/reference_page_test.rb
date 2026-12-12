# frozen_string_literal: true

require "open3"
require_relative "test_helper"
require_relative "../script/reference_docs"

class ReferencePageTest < Minitest::Test
  def test_every_method_of_the_contract_has_its_entry
    assert_empty ReferenceDocs.new.problems
  end

  def test_the_page_and_its_images_are_up_to_date
    skip CORPUS_MISSING_MESSAGE unless File.directory?(ReferenceDocs::DATA_DIRECTORY)
    skip "rouge, in the Gemfile's development group, highlights the page's examples" unless rouge?

    assert_empty ReferenceDocs.new.stale, "run bundle exec rake docs:reference"
  end

  def test_an_example_on_a4_gives_its_size_in_whole_points
    pdf = Gamba.document(page_size: "A4") { |document| document.text "Alice" }.to_s

    assert_equal [[595, 842]], ReferenceDocs::Example.new("a4", "", pdf, 1).sizes
  end

  def test_a_page_turned_a_quarter_is_as_wide_as_it_is_drawn
    label = Gamba.document(page_size: [144, 72], margin: 6) { |document| document.text "Label 1" }.to_s
    pdf = Gamba.combine([label, {pdf: label, rotate: 90}])

    assert_equal [[144, 72], [72, 144]], ReferenceDocs::Example.new("combine", "", pdf, 2).sizes
  end

  def test_a_section_never_takes_an_id_site_js_fills
    reference = ReferenceDocs.new
    reference.instance_variable_get(:@sections).first["id"] = "documents"

    assert_includes reference.problems, "script/reference.yml: ids the page or docs/site.js already use: documents"
  end

  def test_a_digest_is_the_same_whichever_of_gamba_and_gamba_prawn_loads_first
    pdf = Gamba.document(page_size: [120, 60], margin: 6) { |document| document.text "Alice" }.to_s
    digests = Tempfile.create(["example", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.flush
      %w[gamba gamba/prawn].map do |library|
        script = "require #{library.inspect}; require #{File.expand_path("../script/reference_docs", __dir__).inspect}; " \
          "print ReferenceDocs::Example.new(\"alice\", \"\", File.binread(#{file.path.inspect}), 1).digest"
        output, status = Open3.capture2(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", script)
        assert_predicate status, :success?
        output
      end
    end

    assert_equal 1, digests.uniq.size, digests.inspect
  end

  def test_an_example_drawing_more_pages_than_its_entry_says_is_refused
    skip CORPUS_MISSING_MESSAGE unless File.directory?(ReferenceDocs::DATA_DIRECTORY)
    entry = {"id" => "two-pages", "example" => %(document.text "Alice"\ndocument.page_break\ndocument.text "Bob"\n), "page" => [120, 60], "alt" => "Alice"}

    error = assert_raises(ArgumentError) { ReferenceDocs.new.send(:example, entry) }
    assert_includes error.message, "two-pages: its example draws 2 pages, give pages: 2"
  end

  # The reader's limit is for hostile files: a flat image inflates far past it.
  def test_a_large_flat_image_has_its_digest
    rows = ("\x00".b + ("\x00".b * 4 * 2000)) * 2000
    png = "\x89PNG\r\n\x1A\n".b + chunk("IHDR", [2000, 2000, 8, 6, 0, 0, 0].pack("NNCCCCC")) + chunk("IDAT", Zlib.deflate(rows)) + chunk("IEND", "")
    pdf = Gamba.document { |document| document.image StringIO.new(png), height: 50 }.to_s

    assert_match(/\A\h{10}\z/, ReferenceDocs::Example.new("logo", "", pdf, 1).digest)
  end

  def test_the_resolution_images_are_drawn_at_is_in_the_digest
    resolution = ReferenceDocs::RESOLUTION
    digests = [resolution, resolution * 2].map do |drawn_at|
      ReferenceDocs.send(:remove_const, :RESOLUTION)
      ReferenceDocs.const_set(:RESOLUTION, drawn_at)
      ReferenceDocs::Example.new("box", "", minimal_pdf, 1).digest
    end

    assert_equal 2, digests.uniq.size
  ensure
    ReferenceDocs.send(:remove_const, :RESOLUTION)
    ReferenceDocs.const_set(:RESOLUTION, resolution)
  end

  def test_numbers_side_by_side_keep_their_own_digest
    digests = ["12 3", "1 23"].map { ReferenceDocs::Example.new("box", "", minimal_pdf(media_box: "0 0 #{_1}"), 1).digest }

    assert_equal 2, digests.uniq.size
  end

  def test_which_object_a_repeated_reference_reaches_is_in_the_digest
    digests = ["4 0 R", "5 0 R"].map do |again|
      pdf = minimal_pdf(page: "/Resources << /Fonts [4 0 R 5 0 R #{again}] >>", objects: ["<< /Name /alice >>", "<< /Name /bob >>"])
      ReferenceDocs::Example.new("fonts", "", pdf, 1).digest
    end

    assert_equal 2, digests.uniq.size
  end

  def test_an_object_reached_directly_or_by_reference_keeps_its_own_digest
    pdfs = [
      minimal_pdf(page: "/Things [<< /Font 4 0 R >> 4 0 R]", objects: ["<< /Name /alice >>", "<< /Font 4 0 R >>"]),
      minimal_pdf(page: "/Things [5 0 R 5 0 R]", objects: ["<< /Name /alice >>", "<< /Font 4 0 R >>"])
    ]
    digests = pdfs.map { ReferenceDocs::Example.new("things", "", _1, 1).digest }

    assert_equal 2, digests.uniq.size
  end

  def test_what_the_catalog_says_of_form_fields_is_in_the_digest
    digests = %w[true false].map do |need_appearances|
      ReferenceDocs::Example.new("form", "", minimal_pdf(catalog: "/AcroForm << /NeedAppearances #{need_appearances} >>"), 1).digest
    end

    assert_equal 2, digests.uniq.size
  end

  def test_an_example_raising_an_error_of_its_own_names_its_entry
    skip CORPUS_MISSING_MESSAGE unless File.directory?(ReferenceDocs::DATA_DIRECTORY)
    entry = {"id" => "broken", "example" => "raise Gamba::Invoice::RuleViolation.new([])\n", "page" => [120, 60], "alt" => "Nothing"}

    error = assert_raises(ArgumentError) { ReferenceDocs.new.send(:example, entry) }
    assert_includes error.message, "script/reference.yml, broken:"
    assert_kind_of Gamba::Invoice::RuleViolation, error.cause
  end

  def test_the_entries_are_checked_whatever_the_locale
    external = Encoding.default_external
    Encoding.default_external = Encoding::US_ASCII

    assert_empty ReferenceDocs.new.problems
  ensure
    Encoding.default_external = external
  end

  private

  def minimal_pdf(media_box: "0 0 100 100", catalog: "", page: "", objects: [])
    objects = ["<< /Type /Catalog /Pages 2 0 R #{catalog} >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>", "<< /Type /Page /Parent 2 0 R /MediaBox [#{media_box}] #{page} >>", *objects]
    pdf = +"%PDF-1.7\n"
    offsets = objects.each_with_index.map do |object, index|
      offset = pdf.bytesize
      pdf << "#{index + 1} 0 obj\n#{object}\nendobj\n"
      offset
    end
    xref = pdf.bytesize
    pdf << "xref\n0 #{objects.size + 1}\n0000000000 65535 f \n" << offsets.map { format("%010d 00000 n \n", _1) }.join
    pdf << "trailer\n<< /Size #{objects.size + 1} /Root 1 0 R >>\nstartxref\n#{xref}\n%%EOF\n"
  end

  def chunk(type, content)
    [content.bytesize].pack("N") + type.b + content.b + [Zlib.crc32(type + content)].pack("N")
  end

  def rouge?
    require "rouge"
    true
  rescue LoadError
    false
  end
end
