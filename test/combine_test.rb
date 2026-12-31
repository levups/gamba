# frozen_string_literal: true

require_relative "test_helper"
require "gamba/prawn"
require "digest"
require "timeout"
require_relative "support/pdf_objects"

# Gamba.combine reads PDFs written by others: the pages must come out as they were drawn, whatever the file's
# structure, and a damaged file must fail with an error Gamba names. COMBINE_FUZZ_SEED and COMBINE_FUZZ_CASES choose
# the damaged files.
class CombineTest < Minitest::Test
  LETTER = [612, 792].freeze
  LABEL = [288, 432].freeze
  A4 = [595.28, 841.89].freeze
  FUZZ_SEED = Integer(ENV.fetch("COMBINE_FUZZ_SEED", "20261103"))
  FUZZ_CASES = Integer(ENV.fetch("COMBINE_FUZZ_CASES", "300"))
  QPDF_VARIANTS = {
    "an xref table" => %w[--object-streams=disable],
    "object streams" => %w[--object-streams=generate],
    "40-bit RC4" => %w[--allow-weak-crypto --encrypt "" owner 40 --],
    "128-bit RC4" => %w[--allow-weak-crypto --encrypt "" owner 128 --use-aes=n --],
    "AES-128" => %w[--encrypt "" owner 128 --use-aes=y --],
    "AES-256" => %w[--encrypt "" owner 256 --]
  }.freeze

  def test_without_options_the_pages_follow_one_another_as_they_were
    alice = document("alice")
    bob = document("bob", pages: 2)

    combined = Gamba.combine([alice, bob])

    assert_equal rasterized(alice) + rasterized(bob), rasterized(combined)
  end

  # Sources without outlines, forms or tags combine into the file Gamba 2.2.0 wrote, before those were carried over,
  # byte for byte, but for the appearance a page turned to landscape no longer refers to, which goes. Pinned by each
  # object, its number and its decoded stream rather than by the bytes, which change with the zlib that compressed them.
  def test_sources_without_outlines_forms_or_tags_combine_as_before
    alice = classic_pdf({4 => stream("BT /F1 24 Tf 72 700 Td (alice) Tj ET")})
    label = classic_pdf({3 => PAGE.sub("612 792", "288 432"), 4 => stream("BT /F1 12 Tf 20 400 Td (bob) Tj ET 10 10 100 50 re S")})
    combinations = {
      "4b7dc77b" => [[alice, label, two_rotated_pages_sharing_a_stamp]],
      "5286c49f" => [[label, alice, two_rotated_pages_sharing_a_stamp], {page_size: LABEL, orientation: :portrait}],
      "2c9953aa" => [[two_rotated_pages_sharing_a_stamp, alice], {page_size: "A4", orientation: :landscape}],
      "a3ae5d07" => [[label] * 20]
    }

    digests = combinations.values.map { |sources, options| Digest::SHA256.hexdigest(objects_written(Gamba.combine(sources, **options.to_h)))[0, 8] }

    assert_equal combinations.keys, digests
  end

  def test_files_qpdf_rewrote_draw_the_same_pages
    skip "qpdf is not installed" unless system("qpdf", "--version", out: File::NULL)

    original = document("alice", pages: 2)
    QPDF_VARIANTS.each do |name, arguments|
      variant = qpdf(original, arguments.map { |argument| (argument == '""') ? "" : argument })

      assert_equal rasterized(original), rasterized(Gamba.combine([variant])), "a file with #{name}"
    end
  end

  def test_an_explicit_page_size_is_in_points_even_with_a_custom_user_unit
    source = Prawn::Document.new(page_size: [400, 600]) do
      min_version(1.7)
      state.page.dictionary.data[:UserUnit] = 2
      text "Alice"
    end.render
    [[200, 300], [400, 600]].each do |size|
      objects = PdfObjects.new(Gamba.combine([source], page_size: size))
      page = objects.value(objects.pages.first)

      assert_equal size, page["/MediaBox"].last(2).map { |length| length * page.fetch("/UserUnit", 1) }
    end
    original = PdfObjects.new(Gamba.combine([source]))
    assert_equal 2, original.value(original.pages.first)["/UserUnit"]
  end

  def test_a_page_size_scales_each_page_from_its_lower_left_corner_keeping_its_proportions
    source = document("alice", page_size: "LETTER")
    scale = [LABEL[0].to_f / LETTER[0], LABEL[1].to_f / LETTER[1]].min.round(4)

    combined = Gamba.combine([source], page_size: LABEL)

    assert_equal [[0, 0, 288, 432]], media_boxes(combined)
    expected = glyphs(source).map { |character, x, y| [character, x * scale, LABEL[1] - (LETTER[1] - y) * scale] }
    assert_glyphs_near expected, glyphs(combined)
  end

  def test_a_page_the_other_way_round_turns_a_quarter_counterclockwise
    combined = Gamba.combine([document("alice", page_size: "LETTER")], page_size: A4, orientation: :landscape)

    assert_equal [[0, 0, 841.89, 595.28]], media_boxes(combined)
    xs, ys = glyphs(combined).map { _1.drop(1) }.transpose
    assert_in_delta xs.min, xs.max, 0.5, "the line runs upward"
    assert_equal ys.sort.reverse, ys
  end

  def test_a_rotated_page_is_drawn_as_viewers_showed_it
    skip "qpdf is not installed" unless system("qpdf", "--version", out: File::NULL)

    rotated = qpdf(document("alice", page_size: "LETTER"), %w[--rotate=+90])

    combined = Gamba.combine([rotated], orientation: :landscape)

    assert_equal [[0, 0, 792, 612]], media_boxes(combined)
    assert_glyphs_near glyphs(rotated), glyphs(combined)
  end

  def test_turning_a_link_keeps_its_point_order_and_the_unspecified_xyz_axis
    source = Prawn::Document.new(page_size: [400, 600]) do
      min_version(1.7)
      link_annotation [100, 400, 200, 440], QuadPoints: [100, 400, 200, 400, 200, 440, 100, 440], Dest: dest_xyz(nil, 440)
    end.render
    objects = PdfObjects.new(Gamba.combine([source], orientation: :landscape))
    link = objects.value(objects.value(objects.pages.first)["/Annots"].first)

    assert_equal [160, 100, 200, 200], link["/Rect"]
    assert_equal [200, 100, 200, 200, 160, 200, 160, 100], link["/QuadPoints"]
    assert_equal [objects.pages.first, "/XYZ", 160, nil, nil], link["/Dest"]
  end

  def test_a_links_quadrilaterals_move_with_its_rectangle
    source = Prawn::Document.new(page_size: [400, 600]) do
      min_version(1.7)
      link_annotation [100, 400, 200, 440], QuadPoints: [100, 400, 200, 400, 200, 440, 100, 440], Dest: dest_fit(state.page)
    end.render
    objects = PdfObjects.new(Gamba.combine([source], page_size: [200, 300]))
    link = objects.value(objects.value(objects.pages.first)["/Annots"].first)

    assert_equal [50, 200, 100, 220], link["/Rect"]
    assert_equal [50, 200, 100, 200, 100, 220, 50, 220], link["/QuadPoints"]
  end

  def test_annotations_move_with_their_page
    source = Prawn::Document.new(page_size: "LETTER", margin: 0) do
      text "alice"
      link_annotation([100, 200, 300, 400], A: {Type: :Action, S: :URI, URI: PDF::Core::LiteralString.new("https://example.com")})
    end.render
    scale = (LABEL[0].to_f / LETTER[0]).round(4)

    combined = Gamba.combine([source], page_size: LABEL)

    reader = PDF::Core::Reader.new(combined)
    _, page = reader.pages.first
    rectangle = reader.resolve(reader.resolve(page[:Annots]).first)[:Rect].map(&:to_f)
    [100, 200, 300, 400].zip(rectangle).each { |original, moved| assert_in_delta original * scale, moved, 0.01 }
  end

  def test_an_annotation_two_pages_share_moves_once
    combined = Gamba.combine([two_rotated_pages_sharing_a_stamp], orientation: :landscape)

    reader = PDF::Core::Reader.new(combined)
    rectangles = reader.pages.map { |_, page| reader.resolve(reader.resolve(page[:Annots]).first)[:Rect].map(&:to_f) }
    assert_equal [[10.0, 10.0, 30.0, 110.0]] * 2, rectangles
  end

  def test_annotation_appearances_turn_with_their_page
    source = two_rotated_pages_sharing_a_stamp

    combined = Gamba.combine([source], orientation: :landscape)

    assert_equal rasterized(source), rasterized(combined)
  end

  def test_a_page_size_without_orientation_is_used_as_given
    assert_equal [[0, 0, 432, 288]], media_boxes(Gamba.combine([document("alice")], page_size: [432, 288]))
  end

  def test_pdf_numbers_and_references_keep_their_values
    random = Random.new(42)
    samples = Array.new(3_000) do
      digits = random.rand(10**random.rand(1..22)).to_s
      case random.rand(4)
      when 0 then [digits, digits.to_i]
      when 1 then ["-#{digits}", -digits.to_i]
      when 2
        decimal = digits.dup.insert(random.rand(0..digits.size), ".")
        [decimal, PDF::Core::Real.new(source: decimal)]
      else
        generation = ["0", "00", random.rand(1..65_535).to_s].sample(random:)
        ["#{digits}\t#{generation}\nR", PDF::Core::Reader::Ref.new(number: digits.to_i, generation: generation.to_i)]
      end
    end
    source = classic_pdf({6 => "[#{samples.map(&:first).join(" ")}]"})

    assert_equal samples.map(&:last), PDF::Core::Reader.new(source).object(6)
  end

  def test_names_that_read_alike_once_escaped_differ_stay_apart
    sources = ["[/F#201]", "[/F 1]"].map do |array|
      classic_pdf({3 => PAGE.sub(/>>\z/, "/Mark 6 0 R >>"), 4 => stream("BT /F1 24 Tf 72 700 Td (alice) Tj ET"), 6 => array})
    end

    reader = PDF::Core::Reader.new(Gamba.combine(sources))
    marks = reader.pages.map { |_, page| PDF::Core.serialize(reader.resolve(page[:Mark])) }
    assert_equal ["[/F#201]", "[/F 1]"], marks
  end

  def test_a_batch_of_identical_labels_stores_what_they_share_once
    batch = Gamba.combine([document("alice")] * 10, page_size: LABEL)

    reader = PDF::Core::Reader.new(batch)
    fonts = reader.pages.map { |_, page| reader.resolve(reader.resolve(page[:Resources])[:Font]).values }
    assert_equal 10, fonts.size
    assert_equal 1, fonts.flatten.uniq.size
  end

  def test_an_incremental_update_replaces_what_it_updates
    original = classic_pdf({4 => stream("BT /F1 24 Tf 72 700 Td (alice) Tj ET")})
    updated = append_update(original, {4 => stream("BT /F1 24 Tf 72 700 Td (bob) Tj ET")})

    assert_equal "bob", glyphs(Gamba.combine([updated])).map(&:first).join
  end

  def test_an_encrypted_file_with_object_streams_and_a_wrong_xref_is_rebuilt
    skip "qpdf is not installed" unless system("qpdf", "--version", out: File::NULL)

    original = document("alice")
    encrypted = qpdf(original, ["--object-streams=generate", "--encrypt", "", "owner", "256", "--"])
    broken = encrypted.sub(/startxref\s+\d+/) { |line| line.sub(/\d+\z/) { (_1.to_i - 7).to_s } }

    assert_equal rasterized(original), rasterized(Gamba.combine([broken]))
  end

  def test_a_crypt_filter_without_a_top_level_length_is_128_bits
    skip "qpdf is not installed" unless system("qpdf", "--version", out: File::NULL)

    original = document("alice")
    encrypted = qpdf(original, ["--object-streams=disable", "--allow-weak-crypto", "--encrypt", "", "owner", "128", "--use-aes=n", "--force-V4", "--"])
    without_length = encrypted.sub(%r{/Length 128(?=[^0-9])}n) { " " * _1.bytesize }

    assert_equal rasterized(original), rasterized(Gamba.combine([without_length]))
  end

  def test_offsets_the_xref_table_got_wrong_are_found_by_scanning_the_file
    original = classic_pdf({4 => stream("BT /F1 24 Tf 72 700 Td (alice) Tj ET")})
    shifted = original.sub("%PDF-1.4\n", "%PDF-1.4\n% inserted after the offsets were counted\n")

    assert_equal "alice", glyphs(Gamba.combine([shifted])).map(&:first).join
  end

  def test_literal_strings_names_and_reals_are_written_back_as_they_mean
    text = "(a\\(b\\)c \\101\\
d) Tj"
    source = classic_pdf({4 => stream("BT /F#31 24 Tf 72.25 700.125 Td #{text} ET")}, font_name: "F#31")

    combined = Gamba.combine([source])

    assert_equal "a(b)c Ad", glyphs(combined).map(&:first).join
    assert_equal [72.25], glyphs(combined).first(1).map { _1[1].round(2) }
  end

  def test_an_empty_object_stream_with_a_predictor_reads_as_empty
    empty = "<< /Type /ObjStm /N 0 /First 0 /Filter /FlateDecode /DecodeParms << /Predictor 12 /Columns 4 >> " \
      "/Length #{Zlib::Deflate.deflate("").bytesize} >>\nstream\n#{Zlib::Deflate.deflate("")}\nendstream"
    source = classic_pdf({4 => stream("BT /F1 24 Tf 72 700 Td (alice) Tj ET"), 6 => empty})

    # Offsets shifted: the reader rebuilds the xref by scanning, and opens every object stream it finds.
    shifted = source.sub("%PDF-1.4\n", "%PDF-1.4\n% inserted after the offsets were counted\n")

    assert_equal "alice", glyphs(Gamba.combine([shifted])).map(&:first).join
  end

  def test_a_file_that_needs_a_password_is_refused_by_name
    locked = Prawn::Document.new { text "alice" }.tap { _1.encrypt_document(user_password: "secret") }.render

    assert_raises(Prawn::Errors::EncryptedPDF) { Gamba.combine([locked]) }
  end

  def test_something_that_is_not_a_pdf_is_refused_by_name
    assert_raises(Prawn::Errors::MalformedPDF) { Gamba.combine(["alice"]) }
  end

  def test_a_source_gives_the_pages_chosen_in_their_order_turned_as_asked
    bob = document("bob", pages: 3)

    combined = Gamba.combine([document("alice"), {pdf: bob, pages: [3, 1]}, {pdf: bob, pages: 2..2, rotate: 90}])

    assert_equal rasterized(document("alice")) + rasterized(bob).values_at(2, 0), rasterized(combined).first(3)
    assert_equal [nil, nil, nil, 90], PdfObjects.new(combined).pages.map { PdfObjects.new(combined).value(_1)["/Rotate"] }
    assert_equal 4, Gamba.page_count(combined)
  end

  # Combined or drawn with pdf_page, a page declares a version that exists; Gamba writes 1.5 at least.
  def test_the_version_written_is_one_that_exists
    {["1.4", "/1.75"] => "1.7", ["1.9", nil] => "2.0", ["9.9", nil] => "2.0", ["1.4", "/1e999"] => "1.5"}.each do |(header, version), written|
      source = classic_pdf({1 => "<< /Type /Catalog /Pages 2 0 R #{"/Version #{version}" if version} >>"}).sub("%PDF-1.4", "%PDF-#{header}")

      assert_equal "%PDF-#{written}", Gamba.combine([source])[0, 8], [header, version].inspect
      assert_equal "%PDF-#{written}", Prawn::Document.new { pdf_page source }.render[0, 8], [header, version].inspect
    end
  end

  def test_a_source_giving_no_page_sets_no_version
    future = classic_pdf({}).sub("%PDF-1.4", "%PDF-2.0")

    assert Gamba.combine([document("alice"), {pdf: future, pages: []}]).start_with?("%PDF-1.5\n")
  end

  # A pipe reads once: an IO given twice gives its pages twice, read from where the caller left it.
  def test_an_io_given_twice_is_read_once
    pipe = Object.new
    bytes = document("alice")
    pipe.define_singleton_method(:read) { bytes.tap { bytes = +"" } }
    bob = document("bob", page_size: "A4")
    after_bob = StringIO.new(bob + document("alice", page_size: "LETTER"))
    after_bob.read(bob.bytesize)

    assert_equal 2, Gamba.page_count(Gamba.combine([pipe, pipe]))
    assert_equal [[0, 0, *LETTER]] * 2, media_boxes(Gamba.combine([after_bob, after_bob]))
    alice = StringIO.new(document("alice"))
    assert_equal 4, Gamba.page_count(Gamba.combine([alice, {pdf: alice, pages: [1]}, StringIO.new(document("bob")), alice]))
  end

  def test_sources_are_walked_once
    bob = document("bob")

    assert_equal 2, Gamba.page_count(Gamba.combine([1, 2].lazy.map { StringIO.new(bob) }))
  end

  def test_bookmarks_written_in_place_are_copied
    bookmarks = classic_pdf({
      1 => "<< /Type /Catalog /Pages 2 0 R /Outlines 6 0 R >>",
      6 => "<< /Type /Outlines /First << /Title (Alice) /Next << /Title (Bob) >> >> >>"
    })

    assert_equal 2, mutool(Gamba.combine([bookmarks]), "outline").lines.size
  end

  def test_a_combine_used_again_counts_bookmarks_afresh
    bookmarks = classic_pdf({
      1 => "<< /Type /Catalog /Pages 2 0 R /Outlines 6 0 R >>",
      6 => "<< /Type /Outlines /First 7 0 R >>",
      7 => "<< /Title (Alice) /Next 8 0 R >>",
      8 => "<< /Title (Bob) >>"
    })
    limit = Gamba::Combine::MAX_OUTLINE_ITEMS
    begin
      Gamba::Combine.send(:remove_const, :MAX_OUTLINE_ITEMS)
      Gamba::Combine.const_set(:MAX_OUTLINE_ITEMS, 1)
      combine = Gamba::Combine.new
      Timeout.timeout(5) { combine.call([bookmarks]) }

      assert PDF::Core::Reader.new(Timeout.timeout(5) { combine.call([bookmarks]) }).catalog[:Outlines]
    ensure
      Gamba::Combine.send(:remove_const, :MAX_OUTLINE_ITEMS) if Gamba::Combine.const_defined?(:MAX_OUTLINE_ITEMS, false)
      Gamba::Combine.const_set(:MAX_OUTLINE_ITEMS, limit)
    end
  end

  # Two bookmarks, each holding both: each is copied once, instead of 2 to the power of the depth.
  def test_bookmarks_linked_in_a_loop_are_copied_once
    bookmarks = classic_pdf({
      1 => "<< /Type /Catalog /Pages 2 0 R /Outlines 6 0 R >>",
      6 => "<< /Type /Outlines /First 7 0 R >>",
      7 => "<< /Title (Alice) /Next 8 0 R /First 7 0 R >>",
      8 => "<< /Title (Bob) /First 7 0 R >>"
    })

    combined = Timeout.timeout(5) { Gamba.combine([bookmarks]) }
    assert_equal 2, mutool(combined, "outline").lines.size
  end

  def test_xyz_links_follow_the_destination_pages_scale
    source = Prawn::Document.new(page_size: [200, 300]) do
      start_new_page(size: [400, 600])
      target = dest_xyz(100, 440, 2)
      add_dest "second", target
      go_to_page(1)
      link_annotation [0, 0, 40, 20], Dest: target
      link_annotation [0, 30, 40, 50], A: {S: :GoTo, D: PDF::Core::LiteralString.new("second")}
    end.render
    objects = PdfObjects.new(Gamba.combine([source], page_size: [200, 300]))
    direct, action = objects.value(objects.pages.first)["/Annots"].map { objects.value(_1) }

    assert_equal [objects.pages.last, "/XYZ", 50, 220, 2], direct["/Dest"]
    assert_equal direct["/Dest"], action["/A"]["/D"]
  end

  def test_identical_actions_resolve_a_name_in_their_own_source
    sources = [100, 200].map do |left|
      Prawn::Document.new(page_size: [400, 600]) do
        add_dest "second", dest_xyz(ref!(left), 440, 2)
        link_annotation [0, 30, 40, 50], A: ref!(S: :GoTo, D: PDF::Core::LiteralString.new("second"))
      end.render
    end
    objects = PdfObjects.new(Gamba.combine(sources, page_size: [200, 300]))
    objects.pages.zip([50, 100]).each do |page, left|
      link = objects.value(objects.value(page)["/Annots"].first)
      assert_equal [page, "/XYZ", left, 220, 2], objects.value(link["/A"])["/D"]
    end
  end

  def test_bookmarks_and_named_link_destinations_land_on_the_copies
    alice = Prawn::Document.new do
      text "alice 1"
      start_new_page
      text "alice 2"
      add_dest("second", dest_fit(state.page))
      go_to_page(1)
      link_annotation([0, 0, 100, 100], Subtype: :Link, Dest: PDF::Core::LiteralString.new("second"))
      outline.define { section("Alice", destination: 1) { page(title: "Second", destination: 2) } }
    end.render
    bob = Prawn::Document.new do
      text "bob 1"
      start_new_page
      text "bob 2"
      outline.define do
        page(title: "Bob 2", destination: 2)
        page(title: "Bob 1", destination: 1)
      end
    end.render

    combined = Gamba.combine([{pdf: alice, outline: "Alice’s file"}, {pdf: bob, pages: [2]}])

    outline = mutool(combined, "outline").lines.map { _1.strip.split("\t").reject(&:empty?).last(2) }
    assert_equal [["\"Alice’s file\"", "#page=1&view=Fit"], ["\"Alice\"", "#page=1&view=Fit"], ["\"Second\"", "#page=2&view=Fit"],
      ["\"Bob 2\"", "#page=3&view=Fit"]], outline
    objects = PdfObjects.new(combined)
    link = objects.value(objects.value(objects.pages.first)["/Annots"].first)
    assert_equal objects.pages[1], link["/Dest"].first
  end

  def test_split_gives_parts_of_every_pages
    parts = Gamba.split(document("alice", pages: 5), every: 2)

    assert_equal [2, 2, 1], parts.map { Gamba.page_count(_1) }
    assert_equal rasterized(document("alice", pages: 5)), parts.flat_map { rasterized(_1) }
    assert_raises(ArgumentError) { Gamba.split(document("alice"), every: 0) }
  end

  def test_unknown_source_options_and_pages_outside_the_file_are_refused
    alice = document("alice", pages: 2)

    assert_raises(ArgumentError) { Gamba.combine([{pdf: alice, pages: [3]}]) }
    assert_raises(ArgumentError) { Gamba.combine([{pdf: alice, pages: 0..1}]) }
    assert_raises(ArgumentError) { Gamba.combine([{pdf: alice, rotate: 45}]) }
    assert_raises(ArgumentError) { Gamba.combine([{pdf: alice, colour: :red}]) }
    assert_raises(ArgumentError) { Gamba.combine([{pages: [1]}]) }
  end

  def test_ranges_without_an_end_or_far_past_the_file_are_refused_at_once
    alice = document("alice", pages: 2)

    [1..Float::INFINITY, (1..), (..2), 1..10**12, -10**12..1].each do |pages|
      error = Timeout.timeout(5) { assert_raises(ArgumentError) { Gamba.combine([{pdf: alice, pages:}]) } }
      assert_match(/: this PDF has pages 1 to 2\z/, error.message, pages.inspect)
    end
    assert_equal 2, Gamba.page_count(Gamba.combine([{pdf: alice, pages: 1...3}]))
  end

  def test_a_combination_without_pages_is_refused_instead_of_written
    alice = document("alice")
    pageless = classic_pdf({2 => "<< /Type /Pages /Kids [] /Count 0 >>"})

    assert_match(/\Ano pages to combine/, assert_raises(ArgumentError) { Gamba.combine([]) }.message)
    assert_match(/\Ano pages to combine/, assert_raises(ArgumentError) { Gamba.combine([{pdf: alice, pages: []}, {pdf: alice, pages: 2..1}]) }.message)
    assert_match(/\Ano pages to combine/, assert_raises(ArgumentError) { Gamba.combine([pageless, {pdf: alice, pages: []}]) }.message)
    assert_equal "This PDF has no pages", assert_raises(Prawn::Errors::MalformedPDF) { Gamba.combine([pageless, pageless]) }.message
    assert_equal "This PDF has no pages", assert_raises(Prawn::Errors::MalformedPDF) { Gamba.fill(pageless) }.message
    assert_equal "This PDF has no pages", assert_raises(Prawn::Errors::MalformedPDF) { Gamba.split(pageless) }.message
    assert_equal 1, Gamba.page_count(Gamba.combine([alice, pageless]))
  end

  def test_a_node_of_a_damaged_page_tree_is_written_as_a_page
    combined = Gamba.combine([classic_pdf({3 => PAGE.sub("/Type /Page ", "/Type /Leaf /Kids [] /Count 0 ")})])
    _, page = PDF::Core::Reader.new(combined).pages.first

    assert_equal "Page", page[:Type].value
    refute page.key?(:Kids)
    refute page.key?(:Count)
  end

  def test_a_page_tree_node_whose_type_is_damaged_keeps_its_pages
    two_pages = classic_pdf({
      2 => "<< /Type /Pagez /Kids [3 0 R 6 0 R] /Count 2 >>",
      6 => PAGE.sub("/Contents 4 0 R", "/Contents 7 0 R"),
      7 => stream("BT /F1 24 Tf 72 700 Td (bob) Tj ET")
    })

    assert_equal 2, Gamba.page_count(two_pages)
    assert_equal 2, Gamba.page_count(Gamba.combine([two_pages]))
  end

  def test_what_page_tree_keys_on_a_page_lead_to_is_not_written
    page = PAGE.sub("/Type /Page ", "/Type /Page /Kids [6 0 R] /Count 1 ")
    combined = Gamba.combine([classic_pdf({3 => page, 6 => "<< /Title (unreachable) >>"})])

    refute_includes qpdf(combined, %w[--qdf --object-streams=disable --preserve-unreferenced]), "unreachable"
  end

  def test_sources_may_be_any_enumerable
    pageless = classic_pdf({2 => "<< /Type /Pages /Kids [] /Count 0 >>"})

    assert_equal 1, Gamba.page_count(Gamba.combine([document("alice")].each))
    assert_raises(Prawn::Errors::MalformedPDF) { Gamba.combine([pageless].each) }
    assert_raises(ArgumentError) { Gamba.combine([].each) }
  end

  def test_a_source_without_pages_chosen_brings_nothing_along
    bob = Prawn::Document.new do
      text_field "name", at: [0, 700], width: 100, height: 20, value: "Bob"
      outline.define { page(title: "Bob", destination: 1) }
    end.render

    catalog = PdfObjects.new(Gamba.combine([document("alice"), {pdf: bob, pages: [], outline: "Bob’s file"}])).catalog

    assert_nil catalog["/Outlines"]
    assert_nil catalog["/AcroForm"]
  end

  def test_a_damaged_mcid_is_restored_only_when_the_checksum_confirms_the_tag
    original = "/H1 <</MCID 0>> BDC BT /F1 12 Tf (alice) Tj ET EMC"
    damaged = Zlib::Deflate.deflate(original.sub("1 <</MC", "\n\n\n"))
    damaged[-4, 4] = [Zlib.adler32(original)].pack("N")
    combined_stream = lambda do |tag, **options|
      source = classic_pdf({
        1 => "<< /Type /Catalog /Pages 2 0 R /StructTreeRoot 6 0 R >>",
        3 => PAGE.sub("/Contents", "/StructParents 0 /Contents"),
        4 => stream(damaged).sub("/Length", "/Filter /FlateDecode /Length"),
        6 => "<< /Type /StructTreeRoot /K [7 0 R] /ParentTree << /Nums [0 [7 0 R]] >> >>",
        7 => "<< /Type /StructElem /S /#{tag} /P 6 0 R /Pg 3 0 R /K 0 >>"
      })
      reader = PDF::Core::Reader.new(Gamba.combine([source], **options))
      contents = reader.resolve(reader.pages.first.last[:Contents])
      (contents.is_a?(Array) ? reader.resolve(contents.fetch(1)) : contents).data
    end

    assert_equal original, Zlib.inflate(combined_stream.call("H1"))
    assert_equal original, Zlib.inflate(combined_stream.call("H1", page_size: "A4"))
    assert_equal damaged, combined_stream.call("H2")
  end

  def test_a_structure_element_must_belong_to_only_one_parent
    source = classic_pdf({
      1 => "<< /Type /Catalog /Pages 2 0 R /StructTreeRoot 6 0 R >>",
      6 => "<< /Type /StructTreeRoot /K [7 0 R 8 0 R] >>",
      7 => "<< /Type /StructElem /S /Sect /P 6 0 R /K 9 0 R >>",
      8 => "<< /Type /StructElem /S /Sect /P 6 0 R /K 9 0 R >>",
      9 => "<< /Type /StructElem /S /P /P 7 0 R /Pg 3 0 R /K 0 >>"
    })

    assert_raises(Prawn::Errors::MalformedPDF) { Gamba.combine([source]) }
  end

  def test_a_parent_tree_cannot_contain_itself
    source = classic_pdf({
      1 => "<< /Type /Catalog /Pages 2 0 R /StructTreeRoot 6 0 R >>",
      6 => "<< /Type /StructTreeRoot /ParentTree 7 0 R >>",
      7 => "<< /Kids [7 0 R] >>"
    })

    assert_raises(Prawn::Errors::MalformedPDF) { Gamba.combine([source]) }
  end

  def test_nothing_of_a_page_left_out_is_written_even_unreferenced
    literal = ->(text) { PDF::Core::LiteralString.new(text) }
    tagged = Prawn::Document.new do
      add_content "/P <</MCID 0>> BDC BT /F1 12 Tf 72 700 Td (alice kept) Tj ET EMC"
      kept = state.page.dictionary
      start_new_page
      add_content "/P <</MCID 0>> BDC BT /F1 12 Tf 72 700 Td (bob body) Tj ET EMC"
      left_out = state.page.dictionary
      link_annotation([100, 200, 300, 400], A: {Type: :Action, S: :URI, URI: literal.call("https://example.com/bob-link")}, StructParent: 2)
      text_field "bob_field", at: [0, 600], width: 100, height: 20, value: "bob value"
      root = ref!(Type: :StructTreeRoot)
      alice = ref!(Type: :StructElem, S: :P, P: root, Pg: kept, K: 0, Alt: literal.call("alice alt"))
      bob = ref!(Type: :StructElem, S: :P, P: root, Pg: left_out, K: 0, Alt: literal.call("bob alt"), ActualText: literal.call("bob actual"))
      link = ref!(Type: :StructElem, S: :Link, P: root, Pg: left_out, K: [{Type: :OBJR, Obj: left_out.data[:Annots].first, Pg: left_out}])
      root.data.update(K: [alice, bob, link], ParentTree: ref!(Nums: [0, [alice], 1, [bob], 2, link]), ParentTreeNextKey: 3)
      kept.data[:StructParents] = 0
      left_out.data[:StructParents] = 1
      @root.data.update(StructTreeRoot: root, MarkInfo: {Marked: true})
    end.render

    written = qpdf(Gamba.combine([{pdf: tagged, pages: [1]}]), %w[--qdf --object-streams=disable --preserve-unreferenced])

    assert_includes written, "alice kept"
    assert_includes written, "alice alt"
    ["bob body", "bob alt", "bob actual", "bob-link", "bob_field", "bob value"].each { refute_includes written, _1 }
  end

  # An element on a page left out keeps what it marks on a page kept, but not the text standing for all it marked;
  # object references naming no page, and actions of a page kept naming a field of a page left out, lead nowhere.
  def test_nothing_of_a_page_left_out_is_reached_through_what_is_kept
    literal = ->(text) { PDF::Core::LiteralString.new(text) }
    tagged = Prawn::Document.new do
      add_content "/P <</MCID 0>> BDC BT /F1 12 Tf 72 700 Td (alice kept) Tj ET EMC /P <</MCID 1>> BDC EMC"
      kept = state.page.dictionary
      start_new_page
      add_content "/P <</MCID 0>> BDC EMC /P <</MCID 1>> BDC EMC /P <</MCID 2>> BDC EMC"
      left_out = state.page.dictionary
      link_annotation([100, 200, 300, 400], A: {Type: :Action, S: :URI, URI: literal.call("https://example.com/bob-link")})
      text_field "bob_field", at: [0, 600], width: 100, height: 20, value: "bob value"
      link, widget = left_out.data[:Annots]
      go_to_page 1
      # Left with no field, a reset would reset them all: it goes, but one naming a field still there stays, as does
      # one that named none, and one resetting all fields but those named.
      link_annotation([0, 0, 50, 50], A: {S: :Hide, T: widget})
      link_annotation([50, 0, 100, 50], A: {S: :ResetForm, Fields: [widget]})
      link_annotation([100, 0, 150, 50], A: {S: :SubmitForm, F: literal.call("https://example.com/form"), Fields: [widget, literal.call("alice_field")]})
      link_annotation([150, 0, 200, 50], A: {S: :SubmitForm, F: literal.call("https://example.com/every-field"), Fields: []})
      link_annotation([200, 0, 250, 50], A: {S: :ResetForm, Flags: 1, Fields: [widget], Next: {S: :URI, URI: literal.call("https://example.com/all-but")}})
      outlines = ref!(Type: :Outlines, Count: 1)
      item = ref!(Title: literal.call("Reset"), Parent: outlines, A: ref!(S: :ResetForm, Fields: [widget]))
      outlines.data.update(First: item, Last: item)
      @root.data[:Outlines] = outlines
      root = ref!(Type: :StructTreeRoot)
      # An empty element going takes nothing of the page kept: alice keeps her Alt.
      alice = ref!(Type: :StructElem, S: :P, P: root, Pg: kept, Alt: literal.call("alice alt"))
      alice.data[:K] = [0, ref!(Type: :StructElem, S: :Span, P: alice, K: [])]
      section = ref!(Type: :StructElem, S: :Sect, P: root, Pg: left_out)
      both = ref!(Type: :StructElem, S: :P, P: section, Pg: left_out, ActualText: literal.call("both pages"))
      span = ref!(Type: :StructElem, S: :Span, P: both, K: [0, {Type: :MCR, Pg: kept, MCID: 1}])
      both.data[:K] = [span]
      alone = ref!(Type: :StructElem, S: :P, P: section, Pg: left_out, K: 1, Alt: literal.call("bob alone"))
      inherited = ref!(Type: :StructElem, S: :P, P: section, K: 2, Alt: literal.call("bob inherited"))
      section.data[:K] = [both, alone, inherited]
      link_element = ref!(Type: :StructElem, S: :Link, P: root, K: [{Type: :OBJR, Obj: link}])
      form = ref!(Type: :StructElem, S: :Form, P: root, K: [{Type: :OBJR, Obj: widget}])
      # Indirect arrays, as Word and Acrobat write them.
      nums = [0, ref!([alice, span]), 1, ref!([span, alone, inherited])]
      root.data.update(K: [alice, section, link_element, form], ParentTree: ref!(Nums: nums), ParentTreeNextKey: 2)
      kept.data[:StructParents] = 0
      left_out.data[:StructParents] = 1
      @root.data.update(StructTreeRoot: root, MarkInfo: {Marked: true})
    end.render

    combined = Gamba.combine([{pdf: tagged, pages: [1]}])
    written = qpdf(combined, %w[--qdf --object-streams=disable --preserve-unreferenced])
    objects = PdfObjects.new(combined)

    assert_equal 2, objects.value(objects.parent_tree.fetch(0)).compact.size
    ["alice alt", "(alice_field)", "every-field", "all-but", "/Flags 1"].each { assert_includes written, _1 }
    ["both pages", "bob alone", "bob inherited", "bob-link", "bob_field", "bob value", "/Hide", "null"].each { refute_includes written, _1 }
    actions = objects.value(objects.pages.first)["/Annots"].map { objects.value(objects.value(_1)["/A"])&.fetch("/S") }
    assert_equal [nil, nil, "/SubmitForm", "/SubmitForm", "/ResetForm"], actions
    assert_nil objects.catalog["/Outlines"]
  end

  # A form action left acting on no field goes, but the actions chained after it stay, as do those chained after an
  # action kept, wherever the action sits: an annotation, the page itself or a field. An annotation listed on a page left
  # out as well loses its key in the parent tree with its element, instead of a key naming nothing.
  def test_actions_kept_keep_their_chains_without_the_fields_left_out
    literal = ->(text) { PDF::Core::LiteralString.new(text) }
    tagged = Prawn::Document.new do
      kept = state.page.dictionary
      text_field "alice_field", at: [0, 600], width: 100, height: 20
      alice_widget = kept.data[:Annots].last
      start_new_page
      left_out = state.page.dictionary
      text_field "bob_field", at: [0, 600], width: 100, height: 20, value: "bob value"
      widget = left_out.data[:Annots].last
      go_to_page 1
      reset = -> { {S: :ResetForm, Fields: [widget]} }
      uri = ->(text) { {S: :URI, URI: literal.call("https://example.com/#{text}")} }
      link_annotation([0, 0, 50, 50], A: reset.call.merge(Next: uri.call("after-reset")))
      link_annotation([50, 0, 100, 50], A: uri.call("before-reset").merge(Next: reset.call))
      link_annotation([100, 0, 150, 50], A: uri.call("before-array").merge(Next: [reset.call, uri.call("in-array")]))
      link_annotation([200, 0, 250, 50], A: reset.call.merge(Next: [nil, 5, widget, uri.call("past-no-action")]))
      link_annotation([150, 0, 200, 50], A: reset.call.merge(Flags: ref!(1)))
      shared = kept.data[:Annots].last
      left_out.data[:Annots] << shared
      shared.data[:StructParent] = 0
      kept.data[:AA] = {O: reset.call}
      group = ref!(T: literal.call("group"), Kids: [alice_widget], AA: {K: reset.call})
      alice_widget.data[:Parent] = group
      acro_form[:Fields].map! { _1.equal?(alice_widget) ? group : _1 }
      root = ref!(Type: :StructTreeRoot)
      link = ref!(Type: :StructElem, S: :Link, P: root, Pg: left_out, K: [{Type: :OBJR, Obj: shared}])
      root.data.update(K: [link], ParentTree: ref!(Nums: [0, link]), ParentTreeNextKey: 1)
      @root.data.update(StructTreeRoot: root, MarkInfo: {Marked: true})
      # A bookmark to the page left out, kept for the bookmark it held, goes once that one goes.
      outlines = ref!(Type: :Outlines, Count: 1)
      section = ref!(Title: literal.call("Bob section"), Parent: outlines, Dest: [left_out, :Fit])
      child = ref!(Title: literal.call("Reset bob"), Parent: section, A: reset.call)
      section.data.update(First: child, Last: child, Count: 1)
      outlines.data.update(First: section, Last: section)
      @root.data[:Outlines] = outlines
    end.render

    combined = Gamba.combine([{pdf: tagged, pages: [1]}])
    written = qpdf(combined, %w[--qdf --object-streams=disable --preserve-unreferenced])
    objects = PdfObjects.new(combined)
    page = objects.value(objects.pages.first)

    %w[after-reset before-reset before-array in-array past-no-action].each { assert_includes written, _1 }
    ["bob_field", "bob value", "null", "/StructParent ", "/AA", "Bob section", "Reset bob"].each { refute_includes written, _1 }
    actions = page["/Annots"].map { objects.value(objects.value(_1)["/A"])&.fetch("/S") }
    assert_equal [nil, "/URI", "/URI", "/URI", "/URI", "/ResetForm"], actions
    assert_nil objects.catalog["/Outlines"]
  end

  # An action left out gives its place to its chain on every branch that leads to it, once for all the links sharing it;
  # a reset naming its fields as null, as on main, resets them all and stays.
  def test_an_action_left_out_gives_its_place_once_wherever_it_is_reached
    literal = ->(text) { PDF::Core::LiteralString.new(text) }
    source = Prawn::Document.new do
      start_new_page
      text_field "bob_field", at: [0, 600], width: 100, height: 20
      widget = state.page.dictionary.data[:Annots].last
      go_to_page 1
      uri = ->(text, **more) { {S: :URI, URI: literal.call("https://example.com/#{text}"), **more} }
      dropped = ref!(S: :ResetForm, Fields: [widget], Next: uri.call("after-dropped"))
      link_annotation([0, 0, 50, 50], A: uri.call("root", Next: [ref!(uri.call("left", Next: dropped)), ref!(uri.call("right", Next: dropped))]))
      shared = ref!(S: :ResetForm, Fields: [widget], Next: uri.call("shared-after"))
      20.times { link_annotation([50, 0, 100, 50], A: shared) }
      link_annotation([100, 0, 150, 50], A: {S: :ResetForm, Fields: nil})
    end.render

    combined = Gamba.combine([{pdf: source, pages: [1]}])
    written = qpdf(combined, %w[--qdf --object-streams=disable])
    objects = PdfObjects.new(combined)
    actions = objects.value(objects.pages.first)["/Annots"].map { objects.value(objects.value(_1)["/A"]) }

    branches = actions.first["/Next"].map { objects.value(_1) }
    assert_equal ["/URI", "/URI"], branches.map { objects.value(_1["/Next"])&.fetch("/S") }
    assert_equal 1, written.scan("shared-after").size
    assert_equal "/ResetForm", actions.last["/S"]
  end

  # Actions left out that chain to each other twice over stay shared objects once replaced: written inline, each
  # level would double the file.
  def test_actions_left_out_chaining_twice_to_each_other_stay_shared
    source = Prawn::Document.new do
      start_new_page
      text_field "bob_field", at: [0, 600], width: 100, height: 20
      widget = state.page.dictionary.data[:Annots].last
      go_to_page 1
      reset = nil
      16.times { reset = ref!(S: :ResetForm, Fields: [widget], Next: {S: :URI, URI: PDF::Core::LiteralString.new("https://example.com/"), Next: [reset, reset].compact}) }
      link_annotation([0, 0, 50, 50], A: {S: :URI, URI: PDF::Core::LiteralString.new("https://example.com/"), Next: [reset, reset]})
    end.render

    assert_operator Gamba.combine([{pdf: source, pages: [1]}]).bytesize, :<, 2 * source.bytesize
  end

  # A field with no widget sits on no page left out: an action naming it keeps it, whatever pages are kept.
  def test_a_field_without_widget_stays_named_by_actions
    source = Prawn::Document.new do
      text_field "alice_field", at: [0, 600], width: 100, height: 20
      hidden = ref!(FT: :Tx, T: PDF::Core::LiteralString.new("hidden_id"), V: PDF::Core::LiteralString.new("alice-42"))
      acro_form[:Fields] << hidden
      link_annotation([0, 0, 50, 50], A: {S: :SubmitForm, F: PDF::Core::LiteralString.new("https://example.com/submit"), Fields: [hidden]})
      start_new_page
    end.render

    [nil, [1]].each do |pages|
      combined = Gamba.combine([{pdf: source, pages:}])
      objects = PdfObjects.new(combined)
      action = objects.value(objects.value(objects.value(objects.pages.first)["/Annots"].last)["/A"])

      assert_equal "/SubmitForm", action["/S"]
      assert_equal ["u:hidden_id"], action["/Fields"].map { objects.value(_1)["/T"] }
    end
  end

  # /Fields naming its one field without an array, that field on a page left out, names none left: the action goes
  # instead of acting on every field.
  def test_an_action_naming_its_one_field_without_array_goes_with_it
    source = Prawn::Document.new do
      text_field "alice_field", at: [0, 600], width: 100, height: 20
      start_new_page
      text_field "bob_field", at: [0, 600], width: 100, height: 20
      widget = state.page.dictionary.data[:Annots].last
      go_to_page 1
      link_annotation([0, 0, 50, 50], A: {S: :SubmitForm, F: PDF::Core::LiteralString.new("https://example.com/submit"), Fields: widget})
    end.render

    objects = PdfObjects.new(Gamba.combine([{pdf: source, pages: [1]}]))

    assert_nil objects.value(objects.value(objects.pages.first)["/Annots"].last)["/A"]
  end

  # A field naming its one kid without an array keeps it, and the kid its parent.
  def test_a_field_naming_its_one_kid_without_array_stays
    source = Prawn::Document.new do
      text_field "alice_field", at: [0, 600], width: 100, height: 20
      widget = state.page.dictionary.data[:Annots].last
      field = ref!(FT: :Tx, T: PDF::Core::LiteralString.new("solo"), Kids: widget)
      widget.data[:Parent] = field
      acro_form[:Fields].map! { _1.equal?(widget) ? field : _1 }
      start_new_page
      text_field "bob_field", at: [0, 600], width: 100, height: 20
    end.render

    [nil, [1]].each do |pages|
      objects = PdfObjects.new(Gamba.combine([{pdf: source, pages:}]))
      widget = objects.value(objects.value(objects.pages.first)["/Annots"].last)

      assert_equal "u:solo", objects.value(widget["/Parent"])["/T"]
    end
  end

  # Actions left out chaining twice over to the next left out give their place as one action each: the chains taking
  # their places would double at each level.
  def test_actions_left_out_chaining_twice_to_actions_left_out_give_their_place_once
    source = Prawn::Document.new do
      start_new_page
      text_field "bob_field", at: [0, 600], width: 100, height: 20
      widget = state.page.dictionary.data[:Annots].last
      go_to_page 1
      reset = ref!(S: :ResetForm, Fields: [widget], Next: {S: :URI, URI: PDF::Core::LiteralString.new("https://example.com/")})
      40.times { reset = ref!(S: :ResetForm, Fields: [widget], Next: [reset, reset]) }
      link_annotation([0, 0, 50, 50], A: reset)
    end.render

    combined = Timeout.timeout(10) { Gamba.combine([{pdf: source, pages: [1]}]) }

    assert_operator combined.bytesize, :<, 2 * source.bytesize
  end

  # A chain looping back to an action that goes, or reaching past the depth it is walked to, is cut there: no reset
  # left naming no field, which would reset them all, and no action left empty.
  def test_actions_left_out_in_loops_or_past_the_depth_walked_leave_nothing_acting_on_every_field
    literal = ->(text) { PDF::Core::LiteralString.new(text) }
    source = Prawn::Document.new do
      start_new_page
      text_field "bob_field", at: [0, 600], width: 100, height: 20
      widget = state.page.dictionary.data[:Annots].last
      go_to_page 1
      reset = -> { ref!(S: :ResetForm, Fields: [widget]) }
      itself = reset.call.tap { _1.data[:Next] = _1 }
      outer, inner = reset.call, reset.call
      inner.data[:Next] = [outer, ref!(S: :URI, URI: literal.call("https://example.com/after-inner"))]
      outer.data[:Next] = inner
      first, second = reset.call, reset.call
      both = ref!(S: :ResetForm, Fields: [widget], Next: [first, second])
      first.data[:Next] = both
      deep = reset.call
      70.times { |index| deep = ref!(S: :URI, URI: literal.call("https://example.com/#{index}"), Next: deep) }
      [itself, outer, both, deep].each_with_index { |action, index| link_annotation([50 * index, 0, 50 * index + 50, 50], A: action) }
    end.render

    written = qpdf(Timeout.timeout(10) { Gamba.combine([{pdf: source, pages: [1]}]) }, %w[--qdf --object-streams=disable])

    ["null", "<<\n>>", "/ResetForm"].each { refute_includes written, _1 }
    assert_includes written, "after-inner"
  end

  # An action that goes, reached again through many loops while its chain is walked, is answered once.
  def test_an_action_left_out_reached_through_many_loops_is_answered_once
    source = Prawn::Document.new do
      start_new_page
      annotations = state.page.dictionary.data[:Annots] = Array.new(5000) { ref!(Type: :Annot, Subtype: :Widget, FT: :Btn, Rect: [0, 0, 1, 1]) }
      go_to_page 1
      reset = ref!(S: :ResetForm, Fields: annotations * 20)
      reset.data[:Next] = Array.new(2000) { ref!(S: :URI, URI: PDF::Core::LiteralString.new("https://example.com/#{_1}"), Next: reset) }
      link_annotation([0, 0, 50, 50], A: reset)
    end.render

    assert Timeout.timeout(10) { Gamba.combine([{pdf: source, pages: [1]}]) }
  end

  # A chain looping back through an action that goes to a kept action leaves nothing of the one that goes.
  def test_a_kept_action_looping_back_through_one_left_out_leaves_nothing_of_it
    literal = ->(text) { PDF::Core::LiteralString.new(text) }
    source = Prawn::Document.new do
      start_new_page
      text_field "bob_field", at: [0, 600], width: 100, height: 20
      widget = state.page.dictionary.data[:Annots].last
      go_to_page 1
      kept = ref!(S: :URI, URI: literal.call("https://example.com/a"))
      kept.data[:Next] = ref!(S: :ResetForm, Fields: [widget], Next: [kept, ref!(S: :URI, URI: literal.call("https://example.com/b"))])
      link_annotation([0, 0, 50, 50], A: kept)
    end.render

    written = qpdf(Gamba.combine([{pdf: source, pages: [1]}]), %w[--qdf --object-streams=disable])

    ["null", "/ResetForm"].each { refute_includes written, _1 }
    assert_includes written, "example.com/b"
  end

  # A source leaving nothing out keeps its action chains whole, however long.
  def test_a_source_leaving_nothing_out_keeps_long_action_chains
    source = Prawn::Document.new do
      chain = nil
      71.times { |index| chain = ref!({S: :URI, URI: PDF::Core::LiteralString.new("https://example.com/#{index}"), Next: chain}.compact) }
      link_annotation([0, 0, 50, 50], A: chain)
    end.render

    written = qpdf(Gamba.combine([source]), %w[--qdf --object-streams=disable])

    assert_equal 71, written.scan("/S /URI").size
  end

  # A source leaving an annotation out keeps its action chains whole too, however long: they are walked without a
  # depth to stop at.
  def test_a_source_leaving_an_annotation_out_keeps_long_action_chains
    source = Prawn::Document.new do
      chain = nil
      71.times { |index| chain = ref!({S: :URI, URI: PDF::Core::LiteralString.new("https://example.com/#{index}"), Next: chain}.compact) }
      link_annotation([0, 0, 50, 50], A: chain)
      start_new_page
      link_annotation([0, 0, 50, 50], A: {S: :URI, URI: PDF::Core::LiteralString.new("https://example.com/bob")})
    end.render

    written = qpdf(Gamba.combine([{pdf: source, pages: [1]}]), %w[--qdf --object-streams=disable])

    assert_equal 71, written.scan("/S /URI").size
  end

  # Kept actions looping back to each other keep both links, whichever of them a link reaches first.
  def test_kept_actions_looping_back_to_each_other_keep_both_links
    literal = ->(text) { PDF::Core::LiteralString.new(text) }
    source = Prawn::Document.new do
      x = ref!(S: :URI, URI: literal.call("https://example.com/x"))
      y = ref!(S: :URI, URI: literal.call("https://example.com/y"), Next: x)
      x.data[:Next] = y
      link_annotation([0, 0, 50, 50], A: x)
      link_annotation([50, 0, 100, 50], A: y)
      start_new_page
      link_annotation([0, 0, 50, 50], A: {S: :URI, URI: literal.call("https://example.com/bob")})
    end.render

    objects = PdfObjects.new(Gamba.combine([{pdf: source, pages: [1]}]))
    x, y = objects.value(objects.pages.first)["/Annots"].map { objects.value(_1)["/A"] }

    assert_equal y, objects.value(x)["/Next"]
    assert_equal x, objects.value(y)["/Next"]
  end

  # Telling what a page left out lists is an annotation parses it: only the first, and those a link reaches, are told.
  def test_the_annotations_of_a_page_left_out_are_not_read_unless_reached
    points = "0 " * 200_000
    heavy = (10..49).to_h { [_1, "<< /Type /Annot /Subtype /Link /Rect [0 0 1 1] /QuadPoints [#{points}] >>"] }
    source = classic_pdf({
      2 => "<< /Type /Pages /Kids [3 0 R 6 0 R] /Count 2 >>",
      6 => PAGE.delete_suffix(" >>") + " /Annots [7 0 R #{heavy.keys.map { "#{_1} 0 R" }.join(" ")}] >>",
      7 => "<< /Type /Annot /Subtype /Link /Rect [0 0 1 1] >>",
      **heavy
    })

    assert_equal 1, Gamba.page_count(Timeout.timeout(2) { Gamba.combine([{pdf: source, pages: [1]}]) })
  end

  # A table losing rows on pages left out loses its summary too, whether its attributes are one dictionary or a list;
  # a table kept whole keeps the same attributes as a table that lost rows.
  def test_a_table_losing_rows_loses_its_summary
    literal = ->(text) { PDF::Core::LiteralString.new(text) }
    tagged = Prawn::Document.new do
      kept = state.page.dictionary
      start_new_page
      left_out = state.page.dictionary
      root = ref!(Type: :StructTreeRoot)
      table = lambda do |attributes, *rows|
        ref!(Type: :StructElem, S: :Table, P: root, A: attributes).tap do |element|
          element.data[:K] = rows.map { |page, mcid| ref!(Type: :StructElem, S: :TR, P: element, Pg: page, K: mcid) }
        end
      end
      summary = ->(text) { ref!(O: :Table, Summary: literal.call(text)) }
      root.data[:K] = [
        table.call({O: :Table, Summary: literal.call("bob inline summary")}, [kept, 0], [left_out, 0]),
        table.call([{O: :Layout, Placement: :Block}, 0, summary.call("bob listed summary")], [kept, 1], [left_out, 1]),
        table.call(summary.call("shared summary"), [kept, 2], [left_out, 2]),
        table.call(summary.call("shared summary"), [kept, 3])
      ]
      @root.data.update(StructTreeRoot: root, MarkInfo: {Marked: true})
    end.render

    combined = Gamba.combine([{pdf: tagged, pages: [1]}])
    written = qpdf(combined, %w[--qdf --object-streams=disable --preserve-unreferenced])
    objects = PdfObjects.new(combined)
    summaries = objects.of_type("/StructElem").select { _1["/S"] == "/Table" }.map do |table|
      attributes = objects.value(table["/A"])
      (attributes.is_a?(Array) ? attributes : [attributes]).filter_map { objects.value(_1)["/Summary"] if objects.value(_1).is_a?(Hash) }
    end

    assert_equal [[], [], [], ["u:shared summary"]], summaries
    ["bob inline summary", "bob listed summary"].each { refute_includes written, _1 }
  end

  # Attributes listing themselves, as a damaged file may, are looked into once.
  def test_a_table_losing_rows_with_attributes_listing_themselves_is_combined
    source = classic_pdf({
      1 => "<< /Type /Catalog /Pages 2 0 R /StructTreeRoot 8 0 R /MarkInfo << /Marked true >> >>",
      2 => "<< /Type /Pages /Kids [3 0 R 6 0 R] /Count 2 >>",
      6 => PAGE,
      8 => "<< /Type /StructTreeRoot /K [9 0 R] >>",
      9 => "<< /Type /StructElem /S /Table /P 8 0 R /A 12 0 R /K [10 0 R 11 0 R] >>",
      10 => "<< /Type /StructElem /S /TR /P 9 0 R /Pg 3 0 R /K 0 >>",
      11 => "<< /Type /StructElem /S /TR /P 9 0 R /Pg 6 0 R /K 0 >>",
      12 => "[12 0 R]"
    })

    assert_equal 1, Gamba.page_count(Gamba.combine([{pdf: source, pages: [1]}]))
  end

  # What a page left out lists among its annotations that is no annotation is not left out: the page kept that uses
  # it keeps it.
  def test_what_a_page_left_out_lists_as_annotation_but_is_none_stays
    source = Prawn::Document.new do
      text "alice body"
      contents = state.page.dictionary.data[:Contents]
      start_new_page
      text "bob body"
      state.page.dictionary.data[:Annots] = [contents]
    end.render

    written = qpdf(Gamba.combine([{pdf: source, pages: [1]}]), %w[--qdf --object-streams=disable])

    assert_includes written, "alice body"
  end

  # A field whose listed kids all sit on pages left out stays when a widget of a page kept names it as its parent.
  def test_a_field_named_as_parent_by_a_kept_widget_stays
    literal = ->(text) { PDF::Core::LiteralString.new(text) }
    source = Prawn::Document.new do
      text_field "alice_field", at: [0, 600], width: 100, height: 20
      alice = state.page.dictionary.data[:Annots].last
      start_new_page
      text_field "bob_field", at: [0, 600], width: 100, height: 20
      bob = state.page.dictionary.data[:Annots].last
      field = ref!(FT: :Tx, T: literal.call("shared"), V: literal.call("alice value"), Kids: [bob])
      [alice, bob].each { _1.data[:Parent] = field }
      acro_form[:Fields].reject! { _1.equal?(alice) || _1.equal?(bob) }
      acro_form[:Fields] << field
    end.render

    objects = PdfObjects.new(Gamba.combine([{pdf: source, pages: [1]}]))
    widget = objects.value(objects.value(objects.pages.first)["/Annots"].last)

    assert_equal "u:alice value", objects.value(widget["/Parent"])["/V"]
  end

  # A submission naming many fields left out is answered in time linear in its list. They are many and repeated far
  # apart, so that the list does not deflate past what a file may decode.
  def test_a_long_list_of_fields_left_out_is_answered_in_linear_time
    source = Prawn::Document.new do
      start_new_page
      annotations = state.page.dictionary.data[:Annots] = Array.new(5000) { ref!(Type: :Annot, Subtype: :Widget, FT: :Btn, Rect: [0, 0, 1, 1]) }
      go_to_page 1
      link_annotation([0, 0, 50, 50], A: {S: :SubmitForm, Flags: 1, F: PDF::Core::LiteralString.new("https://example.com/"), Fields: annotations * 20})
    end.render

    objects = PdfObjects.new(Timeout.timeout(10) { Gamba.combine([{pdf: source, pages: [1]}]) })

    assert_empty objects.value(objects.value(objects.value(objects.pages.first)["/Annots"].last)["/A"])["/Fields"]
  end

  # A field whose one widget sits on a page left out goes, whatever else its kids list.
  def test_a_field_whose_widget_is_left_out_goes_past_kids_naming_nothing
    literal = ->(text) { PDF::Core::LiteralString.new(text) }
    source = Prawn::Document.new do
      start_new_page
      text_field "bob_field", at: [0, 600], width: 100, height: 20
      widget = state.page.dictionary.data[:Annots].last
      field = ref!(FT: :Tx, T: literal.call("secret_parent"), V: literal.call("hunter2"), Kids: [nil, widget])
      widget.data[:Parent] = field
      acro_form[:Fields].map! { _1.equal?(widget) ? field : _1 }
      go_to_page 1
      link_annotation([0, 0, 50, 50], A: {S: :SubmitForm, F: literal.call("https://example.com/"), Fields: [field]})
    end.render

    written = qpdf(Gamba.combine([{pdf: source, pages: [1]}]), %w[--qdf --object-streams=disable])

    ["hunter2", "secret_parent", "/SubmitForm"].each { refute_includes written, _1 }
  end

  # The triggers of a field reached only as a kept widget's parent lose their actions on fields left out too.
  def test_the_triggers_of_a_kept_widgets_parent_lose_fields_left_out
    source = Prawn::Document.new do
      text_field "alice_field", at: [0, 600], width: 100, height: 20
      widget = state.page.dictionary.data[:Annots].last
      start_new_page
      text_field "bob_field", at: [0, 600], width: 100, height: 20
      bob = state.page.dictionary.data[:Annots].last
      field = ref!(FT: :Tx, T: PDF::Core::LiteralString.new("solo"), Kids: widget, AA: {V: {S: :ResetForm, Fields: [bob]}})
      widget.data[:Parent] = field
      acro_form[:Fields].map! { _1.equal?(widget) ? field : _1 }
    end.render

    written = qpdf(Gamba.combine([{pdf: source, pages: [1]}]), %w[--qdf --object-streams=disable])

    ["/ResetForm", "null"].each { refute_includes written, _1 }
  end

  # Nulls the source wrote stand for nothing left out: an object reference naming none takes no text of its elements,
  # and a submission naming only nulls stays.
  def test_nulls_of_the_source_are_nothing_left_out
    literal = ->(text) { PDF::Core::LiteralString.new(text) }
    source = Prawn::Document.new do
      add_content "/P <</MCID 0>> BDC BT /F1 12 Tf 72 700 Td (alice) Tj ET EMC"
      page = state.page.dictionary
      link_annotation([0, 0, 50, 50], A: {S: :SubmitForm, F: literal.call("https://example.com/submit"), Fields: [nil]})
      root = ref!(Type: :StructTreeRoot)
      section = ref!(Type: :StructElem, S: :Sect, P: root, T: literal.call("Chapter one"), Alt: literal.call("chapter alt"))
      link = ref!(Type: :StructElem, S: :Link, P: section, Pg: page, K: [{Type: :OBJR, Obj: nil}, 0])
      section.data[:K] = [link]
      root.data.update(K: [section], ParentTree: ref!(Nums: [0, [link]]), ParentTreeNextKey: 1)
      page.data[:StructParents] = 0
      @root.data.update(StructTreeRoot: root, MarkInfo: {Marked: true})
      start_new_page
    end.render

    [nil, [1]].each do |pages|
      written = qpdf(Gamba.combine([{pdf: source, pages:}]), %w[--qdf --object-streams=disable])

      ["Chapter one", "chapter alt", "/SubmitForm"].each { assert_includes written, _1 }
    end
  end

  def test_unknown_options_are_refused
    alice = document("alice")

    assert_match(/orientation/, assert_raises(ArgumentError) { Gamba.combine([alice], orientation: :sideways) }.message)
    assert_match(/page size/, assert_raises(ArgumentError) { Gamba.combine([alice], page_size: "B42") }.message)
  end

  def test_damaged_files_fail_cleanly
    samples = [document("alice", pages: 2), classic_pdf({4 => stream("BT /F1 24 Tf 72 700 Td (bob) Tj ET")})]
    if system("qpdf", "--version", out: File::NULL)
      samples += QPDF_VARIANTS.values.map { |arguments| qpdf(samples.first, arguments.map { |argument| (argument == '""') ? "" : argument }) }
    end
    random = Random.new(FUZZ_SEED)
    failures = []
    FUZZ_CASES.times do |index|
      damaged = corrupt(samples.sample(random:), random)
      Timeout.timeout(10) { Gamba.combine([damaged], page_size: LABEL, orientation: :portrait) }
    rescue Prawn::Errors::MalformedPDF, Prawn::Errors::EncryptedPDF
      nil
    rescue Exception => exception # rubocop:disable Lint/RescueException -- a timeout or any crash is the finding
      failures << "case #{index}: #{exception.class}: #{exception.message[0, 200]}\n  #{exception.backtrace&.first}"
    end

    assert_empty failures, "seed #{FUZZ_SEED}"
  end

  def test_a_decompression_bomb_is_refused_before_it_fills_memory
    zeros = Zlib::Deflate.deflate("\0" * 4_000_000) # 4 KB, 100 times as much once inflated as the file holds
    bombs = {
      "one filter" => ["/FlateDecode", zeros],
      "a chain of filters" => ["[/FlateDecode /FlateDecode]", Zlib::Deflate.deflate(zeros)]
    }
    bombs.each do |name, (filter, data)|
      bomb = "<< /Type /ObjStm /N 0 /First 0 /Filter #{filter} /Length #{data.bytesize} >>\nstream\n#{data}\nendstream"
      source = classic_pdf({4 => stream("BT /F1 24 Tf 72 700 Td (alice) Tj ET"), 6 => bomb})
      # Offsets shifted: the reader rebuilds the xref by scanning, and opens every object stream it finds.
      shifted = source.sub("%PDF-1.4\n", "%PDF-1.4\n% inserted after the offsets were counted\n")

      assert_raises(Prawn::Errors::MalformedPDF, "a bomb behind #{name}") { Gamba.combine([shifted]) }
    end
  end

  def test_predictor_parameters_outside_the_specification_are_refused
    readable = ->(colors, bits) { PDF::Core::Reader.new(packed_catalog_pdf(colors:, bits:)).pages.size }

    assert_equal 1, readable.call(32, 8)
    assert_equal 0, readable.call(33, 8), "33 colours"
    assert_equal 0, readable.call(32, 3), "3 bits per component"
  end

  def test_nesting_deeper_than_any_real_file_is_refused
    deep_array = "[" * 100_000 + "]" * 100_000
    deep_dictionary = "<< /A " * 100_000 + ">>" * 100_000
    [deep_array, deep_dictionary].each do |deep|
      source = classic_pdf({1 => "<< /Type /Catalog /Pages 2 0 R /Deep #{deep} >>", 4 => stream("BT ET")})

      assert_raises(Prawn::Errors::MalformedPDF) { Gamba.combine([source]) }
    end
  end

  def test_stray_delimiters_are_skipped_however_many
    source = classic_pdf({1 => "<< /Type /Catalog /Stray #{")" * 100_000} 0 /Pages 2 0 R >>", 4 => stream("BT ET")})

    assert_equal 1, PDF::Core::Reader.new(Gamba.combine([source])).pages.size
  end

  def test_a_chain_of_lengths_deeper_than_any_real_file_is_refused
    chain = (6..10_005).to_h { |number| [number, "<< /Length #{number + 1} 0 R >>\nstream\nx\nendstream"] }
    source = classic_pdf({4 => "<< /Length 6 0 R >>\nstream\nBT ET\nendstream", 10_006 => "1", **chain})

    assert_raises(Prawn::Errors::MalformedPDF) { Gamba.combine([source]) }
  end

  def test_a_long_list_of_objects_is_copied_whole
    chain = (6..20_005).to_h { |number| [number, "[#{number + 1} 0 R]"] }
    source = classic_pdf({3 => PAGE.sub(">> >>", ">> >> /Next 6 0 R"), 4 => stream("BT ET"), 20_006 => "[]", **chain})
    reader = PDF::Core::Reader.new(Gamba.combine([source]))
    length = 0
    link = reader.pages.first[1][:Next]
    while (list = reader.resolve(link)).is_a?(Array) && !list.empty?
      length += 1
      link = list.first
    end

    assert_equal 20_000, length
  end

  def test_objects_parsed_over_and_over_are_refused
    overlapping = "(" + (1000...3000).map { "#{_1} 0 obj (" }.join
    source = classic_pdf({4 => stream("BT /F1 24 Tf 72 700 Td (alice) Tj ET"), 6 => overlapping})
    shifted = source.sub("%PDF-1.4\n", "%PDF-1.4\n% inserted after the offsets were counted\n")

    assert_raises(Prawn::Errors::MalformedPDF) { Gamba.combine([shifted]) }
  end

  def test_an_object_stream_whose_index_misleads_is_read_in_linear_time
    reader = PDF::Core::Reader.new(packed_catalog_pdf(annotations: 20_000))
    # Linear takes 0.4 s on MRI; quadratic, minutes. The margin is for TruffleRuby before its JIT warms up.
    annotations = Timeout.timeout(10) { reader.resolve(reader.pages.first[1][:Annots]).map { reader.resolve(_1) } }

    assert_equal 20_000, annotations.count { |annotation| annotation.is_a?(Hash) && annotation[:Subtype] }
  end

  # Rebuilding the cross-references finds each "N G obj" once: runs of digits, of whitespace, or of headers that
  # never finish, the shapes a backtracking pattern would retry, are read in one pass.
  def test_a_file_rebuilt_from_its_object_headers_is_read_in_linear_time
    ["9" * 4_000_000, "9 " * 2_000_000, "1 0 " * 1_000_000, "1 0 objx" * 500_000].each do |body|
      assert_raises(Prawn::Errors::MalformedPDF) { Timeout.timeout(10) { Gamba.page_count("%PDF-1.7\n#{body}") } }
    end
    damaged = Gamba.combine([document("alice", pages: 2)]).sub(/startxref\s+\d+/, "startxref 1")

    assert_equal 2, Gamba.page_count(damaged)
  end

  def test_a_cross_reference_stream_without_width_is_rebuilt_instead_of_read_forever
    source = packed_catalog_pdf(xref_widths: "[0 0 0] /Size 999999999999")

    assert_equal 1, Timeout.timeout(5) { PDF::Core::Reader.new(Gamba.combine([source])).pages.size }
  end

  def test_loops_in_the_page_tree_and_the_xref_chain_end
    source = classic_pdf({2 => "<< /Type /Pages /Kids [3 0 R 2 0 R] /Count 2 >>", 4 => stream("BT ET")})
    looped = source.sub("/Root 1 0 R", "/Root 1 0 R /Prev #{source[/startxref\s+(\d+)/, 1]}")

    assert_equal 1, Timeout.timeout(5) { PDF::Core::Reader.new(Gamba.combine([looped])).pages.size }
  end

  private

  # Flipped bytes, truncations, and 2 or 4 bytes overwritten with extreme values where a parser may trust them.
  def corrupt(bytes, random)
    bytes = bytes.b.dup
    case random.rand(4)
    when 0 then bytes.byteslice(0, random.rand(bytes.bytesize))
    when 1
      random.rand(1..20).times { bytes.setbyte(random.rand(bytes.bytesize), random.rand(256)) }
      bytes
    when 2
      bytes[random.rand([bytes.bytesize - 4, 1].max), 4] = [[0xFFFFFFFF, 0x7FFFFFFF, 0, 0x10000, random.rand(2**32)].sample(random:)].pack("N")
      bytes
    else
      bytes[random.rand([bytes.bytesize - 2, 1].max), 2] = [[0xFFFF, 0, 0x8000, random.rand(2**16)].sample(random:)].pack("n")
      bytes
    end
  end

  # A PDF 1.5 file whose catalog, and as many annotations as asked, are packed in object stream 6, compressed
  # through a PNG predictor of /Colors colors and bits per component, with a cross-reference stream 7. The xref
  # misplaces each annotation in the object stream, one index too far.
  def packed_catalog_pdf(colors: 1, bits: 8, annotations: 0, xref_widths: "[1 4 2]")
    annotation_numbers = (100...(100 + annotations)).to_a
    packed = {1 => "<< /Type /Catalog /Pages 2 0 R >>"}
    annotation_numbers.each { packed[_1] = "<< /Type /Annot /Subtype /Square /Rect [0 0 10 10] >>" }
    page = PAGE.sub("/Contents 4 0 R", "/Contents 4 0 R /Annots [#{annotation_numbers.map { "#{_1} 0 R" }.join(" ")}]")
    plain = {2 => "<< /Type /Pages /Kids [3 0 R] /Count 1 >>", 3 => page, 4 => stream("BT ET"),
             5 => "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"}

    body = +""
    header = packed.map { |number, value| "#{number} #{body.bytesize}".tap { body << value << "\n" } }.join(" ") + "\n"
    row_width = (colors * bits * 16 + 7) / 8
    decoded = (header + body).b
    decoded << " " * (-decoded.bytesize % row_width)
    predicted = decoded.bytes.each_slice(row_width).map { [0, *_1].pack("C*") }.join
    data = Zlib::Deflate.deflate(predicted)
    plain[6] = "<< /Type /ObjStm /N #{packed.size} /First #{header.bytesize} /Filter /FlateDecode " \
      "/DecodeParms << /Predictor 12 /Colors #{colors} /BitsPerComponent #{bits} /Columns 16 >> /Length #{data.bytesize} >>\n" \
      "stream\n#{data}\nendstream"

    output = +"%PDF-1.5\n".b
    offsets = plain.to_h { |number, value| [number, output.bytesize].tap { output << "#{number} 0 obj\n#{value}\nendobj\n".b } }
    offsets[7] = output.bytesize
    size = [8, *annotation_numbers.map { _1 + 1 }].max
    rows = (0...size).map do |number|
      if offsets.key?(number) then [1, offsets[number], 0]
      elsif number == 1 then [2, 6, 0]
      elsif number.between?(100, 99 + annotations) then [2, 6, 1 + (number - 100 + 1) % annotations]
      else [0, 0, 0]
      end
    end
    xref = Zlib::Deflate.deflate(rows.map { _1.pack("CNn") }.join)
    output << "7 0 obj\n<< /Type /XRef /Size #{size} /W #{xref_widths} /Root 1 0 R /Filter /FlateDecode /Length #{xref.bytesize} >>\n".b
    output << "stream\n".b << xref << "\nendstream\nendobj\nstartxref\n#{offsets[7]}\n%%EOF\n".b
  end

  def document(name, pages: 1, page_size: "A4")
    Prawn::Document.new(page_size:) do
      pages.times do |index|
        start_new_page unless index.zero?
        text "#{name} #{index + 1}", size: 24
      end
    end.render
  end

  def mutool(pdf, *arguments)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "document.pdf")
      File.binwrite(path, pdf)
      Open3.capture2("mutool", "show", path, *arguments).first.force_encoding(Encoding::UTF_8)
    end
  end

  def qpdf(pdf, arguments)
    Dir.mktmpdir do |directory|
      File.binwrite(File.join(directory, "in.pdf"), pdf)
      assert system("qpdf", *arguments, File.join(directory, "in.pdf"), File.join(directory, "out.pdf")), "qpdf #{arguments.join(" ")}"
      File.binread(File.join(directory, "out.pdf"))
    end
  end

  def rasterized(pdf)
    Dir.mktmpdir do |directory|
      File.binwrite(File.join(directory, "document.pdf"), pdf)
      Oracle.rasterize(File.join(directory, "document.pdf"), File.join(directory, "page")).map { File.binread(_1) }
    end
  end

  # [character, x, y], y from the top of the page as MuPDF reports it.
  def glyphs(pdf)
    Dir.mktmpdir do |directory|
      File.binwrite(File.join(directory, "document.pdf"), pdf)
      Oracle.text_layout(File.join(directory, "document.pdf")).flat_map(&:glyphs).map { |character, _, _, x, y| [character, x, y] }
    end
  end

  def assert_glyphs_near(expected, actual)
    assert_equal expected.map(&:first), actual.map(&:first)
    expected.zip(actual).each do |(_, expected_x, expected_y), (character, x, y)|
      assert_in_delta expected_x, x, 0.05, "x of #{character}"
      assert_in_delta expected_y, y, 0.05, "y of #{character}"
    end
  end

  def media_boxes(pdf)
    reader = PDF::Core::Reader.new(pdf)
    reader.pages.map { |_, page| reader.resolve(page[:MediaBox]).map { |value| reader.resolve(value).then { |number| (number.to_f % 1).zero? ? number.to_f.to_i : number.to_f } } }
  end

  PAGE = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>"

  # Two 200x400 pages turned a quarter by /Rotate, sharing one /Annots array: a red and green stamp, 100x20.
  def two_rotated_pages_sharing_a_stamp
    page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 400] /Rotate 90 /Contents 4 0 R /Annots 6 0 R " \
      "/Resources << /Font << /F1 5 0 R >> >> >>"
    stamp = "1 0 0 rg 0 0 100 10 re f 0 1 0 rg 0 10 100 10 re f"
    classic_pdf({
      2 => "<< /Type /Pages /Kids [3 0 R 9 0 R] /Count 2 >>", 3 => page, 9 => page,
      4 => stream("BT /F1 24 Tf 20 300 Td (alice) Tj ET"),
      6 => "[7 0 R]",
      7 => "<< /Type /Annot /Subtype /Stamp /Rect [90 10 190 30] /F 4 /AP << /N 8 0 R >> >>",
      8 => "<< /Type /XObject /Subtype /Form /BBox [0 0 100 20] /Length #{stamp.bytesize} >>\nstream\n#{stamp}\nendstream"
    })
  end

  def stream(content)
    "<< /Length #{content.bytesize} >>\nstream\n#{content}\nendstream"
  end

  # Each object of a PDF by number, its stream decoded and its compressed length left out, then the trailer's root
  # and information dictionary: what the file says, whatever zlib packed it into.
  def objects_written(pdf)
    reader = PDF::Core::Reader.new(pdf)
    plain = lambda do |value|
      case value
      when PDF::Core::Reader::Ref then PDF::Core::Reference.new(value.number, nil)
      when Hash then value.transform_values(&plain)
      when Array then value.map(&plain)
      else value
      end
    end
    containers = %w[ObjStm XRef].map { PDF::Core::Name.new(value: _1) }
    written = (1...reader.next_object_number).filter_map do |number|
      value = reader.object(number)
      next "#{number} #{PDF::Core.serialize(plain.call(value))}" unless value.is_a?(PDF::Core::Reader::Stream)
      next if containers.include?(value.dictionary[:Type])

      "#{number} #{PDF::Core.serialize(plain.call(value.dictionary.except(:Length, :Filter)))} #{reader.decoded(value)}"
    end
    written << "#{reader.version} #{PDF::Core.serialize(plain.call(reader.trailer.slice(:Root, :Info)))}"
    written.join("\n")
  end

  # A PDF 1.4 file with an xref table, as most carriers' label services still write them: catalog 1, pages 2,
  # page 3, its content 4, a standard font 5.
  def classic_pdf(objects, font_name: "F1")
    bodies = {
      1 => "<< /Type /Catalog /Pages 2 0 R >>",
      2 => "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
      3 => PAGE.sub("/F1 ", "/#{font_name} "),
      5 => "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
    }.merge(objects)
    write_section(+"%PDF-1.4\n", bodies.sort.to_h, size: bodies.keys.max + 1)
  end

  def append_update(pdf, objects)
    previous = pdf.scan(/startxref\s+(\d+)/).last.first
    write_section(pdf.dup, objects, size: 6, previous:)
  end

  def write_section(output, objects, size:, previous: nil)
    offsets = objects.to_h { |number, body| [number, output.bytesize].tap { output << "#{number} 0 obj\n#{body}\nendobj\n" } }
    xref = output.bytesize
    output << "xref\n"
    output << "0 1\n0000000000 65535 f \n" if previous.nil?
    offsets.each { |number, offset| output << "#{number} 1\n#{format("%010d", offset)} 00000 n \n" }
    output << "trailer\n<< /Size #{size} /Root 1 0 R#{" /Prev #{previous}" if previous} >>\nstartxref\n#{xref}\n%%EOF\n"
  end
end
