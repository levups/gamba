# frozen_string_literal: true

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

    assert_equal [595, 842], ReferenceDocs::Example.new("a4", "", pdf, 1).size
  end

  def test_an_example_drawing_more_pages_than_its_entry_says_is_refused
    skip CORPUS_MISSING_MESSAGE unless File.directory?(ReferenceDocs::DATA_DIRECTORY)
    entry = {"id" => "two-pages", "example" => %(document.text "Alice"\ndocument.page_break\ndocument.text "Bob"\n), "page" => [120, 60], "alt" => "Alice"}

    error = assert_raises(ArgumentError) { ReferenceDocs.new.send(:example, entry) }
    assert_includes error.message, "two-pages: its example draws 2 pages, give pages: 2"
  end

  # Compressed bytes depend on the zlib Ruby is built with: an image the reader refuses to inflate raises instead.
  def test_a_digest_never_falls_back_to_compressed_bytes
    rows = ("\x00".b + ("\x00".b * 4 * 2000)) * 2000
    png = "\x89PNG\r\n\x1A\n".b + chunk("IHDR", [2000, 2000, 8, 6, 0, 0, 0].pack("NNCCCCC")) + chunk("IDAT", Zlib.deflate(rows)) + chunk("IEND", "")
    pdf = Gamba.document { |document| document.image StringIO.new(png), height: 50 }.to_s

    assert_raises(Gamba::PDF::Core::Reader::LimitExceeded) { ReferenceDocs::Example.new("logo", "", pdf, 1).digest }
  end

  private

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
