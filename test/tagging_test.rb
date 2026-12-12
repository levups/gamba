# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/pdf_objects"
require "gamba/prawn"
require "timeout"
require_relative "../bench/native_bench"

# Tagged PDF, PDF/UA-1 and PDF/A-3a: a structure tree read back with qpdf, checked by veraPDF when installed
# (brew install verapdf), and pages identical to those of the same document untagged.
class TaggingTest < Minitest::Test
  DATA_DIRECTORY = NativeBench::DATA_DIRECTORY
  # veraPDF's profile for each standard of the benchmarks page.
  PROFILE_BY_STANDARD = {"pdf_ua" => "ua1"}.freeze
  TAGGED = {pdf: :ua, pdf_a: :a, lang: "en", info: {Title: "Quarterly report"}}.freeze
  # XMP claiming PDF/UA-1, and nothing else.
  PDF_UA_DESCRIPTION = %(<rdf:Description rdf:about="" xmlns:pdfuaid="http://www.aiim.org/pdfua/ns/id/" pdfuaid:part="1"/>)

  def setup
    skip CORPUS_MISSING_MESSAGE unless File.directory?(DATA_DIRECTORY)
  end

  def test_a_tagged_document_passes_pdf_ua_1_and_pdf_a_3a_alone_and_together
    [{pdf: :ua}, {pdf_a: :a}, {pdf: :ua, pdf_a: :a}].each do |levels|
      pdf = report(**TAGGED.slice(:lang, :info), **levels)

      assert_valid "ua1", pdf if levels[:pdf]
      assert_valid "3a", pdf if levels[:pdf_a]
    end
  end

  def test_the_bench_examples_pass_once_tagged
    paths = Dir[File.join(NativeBench::DIRECTORY, "*.rb")]
    refute_empty paths
    require_verapdf

    paths.each do |path|
      body = File.read(path)
      both = Gamba.document(**TAGGED) { |document| NativeBench.write(document, body, path) }.to_s

      assert_valid "ua1", both
      assert_valid "3a", both
      # As bench/run.rb renders them for the benchmarks page.
      NativeBench::OPTIONS_BY_STANDARD.each_key { |standard| assert_valid PROFILE_BY_STANDARD.fetch(standard), NativeBench.render(body, path, standard) }
    end
  end

  # What used to be measured or drawn through document.prawn, which PDF/UA refuses, in one tagged document.
  def test_the_native_calls_in_place_of_measuring_and_drawing_pass_pdf_ua_1_and_pdf_a_3a
    document = Gamba.document(**TAGGED) do |yielded|
      yielded.register_font "DejaVu", normal: "#{DATA_DIRECTORY}/fonts/DejaVuSans.ttf", bold: "#{DATA_DIRECTORY}/fonts/DejaVuSans-Bold.ttf"
      yielded.style :default, font: "DejaVu", line_height: 1.4
      yielded.missing_glyphs { "?" }
      yielded.text "Quarterly report 翻", role: :h1, size: 18, overflow: :shrink_to_line
      yielded.row(valign: :stretch, min_height: 30) do |row|
        row.text "Wireless loudspeaker with its wall bracket", wrap: :balance
        row.stack(width: 80, valign: :center, background: "eeeeee") { _1.text "1 234 €", width: :fit }
      end
      yielded.table [{label: "Order", value: "2026-0042"}], columns: {label: {width: :fit, min_width: 100}, value: {}}
      yielded.columns(count: 2, gap: [6, 20]) do |columns|
        columns.text "Payment <b>due today</b>, by bank transfer", inline_format: true
        columns.text "Goods remain ours until paid in full."
      end
      yielded.canvas { _1.rectangle [36, 700], 100, 50, dash: 1 }
    end

    assert_valid "ua1", document.to_s
    assert_valid "3a", document.to_s
  end

  def test_a_bench_standard_is_one_the_bench_knows
    assert_raises(KeyError) { NativeBench.render("", "invoice.rb", "pdf_x") }
  end

  def test_the_structure_follows_the_boxes_and_reads_in_their_order
    tree = structure(report(**TAGGED))

    assert_equal "Document", tree[:type]
    assert_equal %w[H1 H2 P L P Figure Table P], tree[:kids].map { _1[:type] }
    list = tree[:kids][3]
    assert_equal [%w[LI LBody], %w[LI LBody]], list[:kids].map { |item| [item[:type], *item[:kids].map { _1[:type] }] }
    assert_equal "u:Two dice", tree[:kids][5][:attributes]["/Alt"]
    assert_equal "u:fr", tree[:kids].last[:attributes]["/Lang"]
  end

  def test_a_list_label_is_read_as_its_item_label_beside_its_body
    document = dejavu(Gamba.document(**TAGGED))
    document.stack(role: :list, numbering: :decimal) do |list|
      %w[Order Pay].each.with_index(1) do |step, number|
        list.row(role: :list_item) do |item|
          item.text "#{number}.", width: 20, role: :list_label
          item.text step
          item.text "Within a week."
        end
      end
    end
    document.stack(role: :list) do |list|
      list.row(role: :list_item) do |item|
        item.text "•", width: 10, role: :list_label
        item.text "Free returns"
      end
    end
    pdf = document.to_s
    ordered, unordered = structure(pdf)[:kids]

    assert_equal({"/O" => "/List", "/ListNumbering" => "/Decimal"}, ordered[:attributes]["/A"])
    assert_equal [%w[Lbl LBody]] * 2, ordered[:kids].map { |item| item[:kids].map { _1[:type] } }
    assert_equal [%w[P P]] * 2, ordered[:kids].map { |item| item[:kids].last[:kids].map { _1[:type] } }
    assert_equal 1, ordered[:kids].first[:kids].first[:content].size
    assert_equal [%w[Lbl LBody]], unordered[:kids].map { |item| item[:kids].map { _1[:type] } }
    assert_nil unordered[:attributes]["/A"]
    assert_nil PdfObjects.new(pdf).marked_content_problem
    assert_valid "ua1", pdf
    assert_valid "3a", pdf
  end

  def test_a_list_label_outside_a_list_item_and_a_numbering_off_a_list_raise
    document = dejavu(Gamba.document(**TAGGED))
    assert_raises_with(Prawn::Errors::PdfUaViolation, /role: :list_label to a text directly in a box of role: :list_item/) do
      document.text "1.", role: :list_label
    end
    assert_raises_with(Prawn::Errors::PdfUaViolation, /directly in a box of role: :list_item/) do
      document.stack(role: :list) { |list| list.stack(role: :list_item) { |item| item.stack(lang: "fr") { _1.text "1.", role: :list_label } } }
    end
    assert_raises_with(ArgumentError, /numbering is :decimals \(did you mean :decimal\?\)/) { document.stack(role: :list, numbering: :decimals) {} }
    assert_raises_with(ArgumentError, /with role: :list, not :list_item/) { document.stack(role: :list_item, numbering: :disc) {} }
    assert_equal Gamba.document { _1.text "1." }.to_s, Gamba.document { _1.text "1.", role: :list_label }.to_s
  end

  def test_a_paragraph_across_a_page_break_stays_one_paragraph
    pdf = report(**TAGGED)
    long = structure(pdf)[:kids][2]

    assert_equal [1, 2], long[:content].map(&:first).uniq
    assert_includes structure_text(pdf), ("A quarterly report gathers sales figures from every region. " * 120).strip
  end

  def test_a_table_across_pages_stays_one_table_with_its_header_once
    tables = []
    walk(structure(report(**TAGGED))) { tables << _1 if _1[:type] == "Table" }
    assert_equal 1, tables.size
    table = tables.first

    assert_equal 81, table[:kids].size
    assert_equal %w[TH TH], table[:kids].first[:kids].map { _1[:type] }
    assert_equal({"/O" => "/Table", "/Scope" => "/Column"}, table[:kids].first[:kids].first[:attributes]["/A"])
    assert(table[:kids].drop(1).all? { |row| row[:kids].map { _1[:type] } == %w[TD TD] })
    assert_operator table[:kids].flat_map { |row| row[:kids].flat_map { _1[:content].map(&:first) } }.uniq.size, :>, 1
  end

  def test_a_header_column_heads_its_rows
    document = dejavu(Gamba.document(**TAGGED))
    document.table([{label: "Total HT", amount: "263,63 €"}, {label: "TVA", amount: "52,73 €"}], columns: {label: {header: true}, amount: {align: :right}})
    document.table([{label: "Total TTC", amount: "316,36 €"}], columns: {label: {header: true}, amount: {}}, header: false)
    pdf = document.to_s
    with_titles, without_titles = structure(pdf)[:kids]
    scopes = ->(table) { table[:kids].map { |row| row[:kids].map { [_1[:type], _1[:attributes].dig("/A", "/Scope")] } } }

    assert_equal [[%w[TH /Column], %w[TH /Column]], [%w[TH /Row], ["TD", nil]], [%w[TH /Row], ["TD", nil]]], scopes.call(with_titles)
    assert_equal [[%w[TH /Row], ["TD", nil]]], scopes.call(without_titles)
    assert_valid "ua1", pdf
    assert_valid "3a", pdf
    plain = ->(columns) { Gamba.document { _1.table([{label: "Total HT", amount: "263.63"}], columns:) }.to_s }
    assert_equal plain.call(label: {}, amount: {}), plain.call(label: {header: true}, amount: {})
    assert_raises_with(ArgumentError, /header is "yes"/) { plain.call(label: {header: "yes"}, amount: {}) }
  end

  def test_marked_content_is_balanced_on_each_page_and_mapped_back_to_its_elements
    reader = PdfObjects.new(report(**TAGGED))

    assert_nil reader.marked_content_problem
    assert_equal reader.pages.size + reader.of_type("/Annot").size, reader.parent_tree.size
  end

  def test_a_link_is_read_in_its_paragraph_with_its_words_and_its_annotation
    document = dejavu(Gamba.document(**TAGGED))
    document.text ["Read the ", {text: "terms of sale", link: "https://example.com/terms"}, " before ordering."]
    pdf = document.to_s
    objects = PdfObjects.new(pdf)
    paragraph = structure(pdf)[:kids].first
    link = paragraph[:kids].first
    annotation = objects.of_type("/Annot").first

    assert_equal [[1, 0], [1, 2]], paragraph[:content]
    assert_equal "Link", link[:type]
    assert_equal [[1, 1]], link[:content]
    objr = link_objects(objects).first["/K"].grep(Hash).find { _1["/Type"] == "/OBJR" }
    assert_equal annotation, objects.value(objr["/Obj"])
    assert_equal objects.pages.first, objr["/Pg"]
    assert_equal "u:terms of sale", annotation["/Contents"]
    assert_equal link_objects(objects).first, objects.value(objects.parent_tree.fetch(annotation["/StructParent"]))
    assert_equal "/S", objects.value(objects.pages.first)["/Tabs"]
    assert_nil objects.marked_content_problem
    assert_nil nested_tagged_sequence(objects)
    assert_valid "ua1", pdf
    assert_valid "3a", pdf
  end

  def test_a_link_wrapped_over_lines_is_one_link_read_whole
    document = dejavu(Gamba.document(**TAGGED))
    document.stack(width: 120) do |narrow|
      narrow.text ["See ", {text: "the terms of sale of the shop", link: "https://example.com/terms"}, "."]
    end
    pdf = document.to_s
    objects = PdfObjects.new(pdf)
    links = []
    walk(structure(pdf)) { links << _1 if _1[:type] == "Link" }
    annotations = objects.of_type("/Annot")

    assert_equal 1, links.size
    assert_operator links.first[:content].size, :>, 1
    assert_equal links.first[:content].size, annotations.size
    assert_equal ["u:the terms of sale of the shop"], annotations.map { _1["/Contents"] }.uniq
    assert_nil nested_tagged_sequence(objects)
    assert_valid "ua1", pdf
  end

  def test_words_read_apart_where_their_line_wraps_or_breaks_and_whole_where_a_word_is_cut
    text = structure_text(word_breaks(**TAGGED))

    ["Covered products are listed on the vendor's site and in its terms of sale.", "Wikke 7 1422 MZ Netherlands",
      "A centred line wraps in the middle of the box.", "A right-aligned line wraps on the right side.",
      "A justified line wraps and spreads its words.", "See the terms of sale of the shop.", "Hyphenation cuts a language word",
      "Buy at a well-known shop", "Supercalifragilisticexpialidocious", "Pneumonoultramicroscopicsilicovolcanoconiosis",
      "Exactly Next", "Fitting Next", "Remise exceptionnelle Uitzonderlijke korting", "A cell of the table wraps"].each { assert_includes text, _1 }
    refute_match(/\S {2}\S/, text)
  end

  def test_word_breaks_move_no_glyph
    tagged = word_breaks(**TAGGED.except(:pdf_a))
    plain = word_breaks(**TAGGED.slice(:lang, :info))
    positions = ->(pdf) { PdfObjects.new(pdf).then { |reader| reader.pages.map { reader.content(_1).scan(/^.* Td$/) } } }

    assert_equal positions.call(plain), positions.call(tagged)
    assert pixels(plain, resolution: 144) == pixels(tagged, resolution: 144), "word breaks move pixels"
    assert_valid "ua1", tagged
  end

  def test_a_font_without_a_space_glyph_leaves_its_lines_joined_rather_than_draw_notdef
    document = dejavu(Gamba.document(**TAGGED.except(:pdf_a)))
    document.prawn.font.define_singleton_method(:glyph_present?) { |character| character != " " && super(character) }
    document.text "Wikke\n1422"
    pdf = document.to_s

    assert_includes structure_text(pdf), "Wikke1422"
    assert_valid "ua1", pdf
  end

  def test_a_link_in_an_artifact_raises_and_an_untagged_link_is_written_as_before
    document = dejavu(Gamba.document(**TAGGED))
    document.header { |stack| stack.text [{text: "example.com", link: "https://example.com"}] }
    document.text "Body"
    assert_raises_with(Prawn::Errors::PdfUaViolation, /in an artifact or a figure/) { document.to_s }

    plain = Gamba.document { _1.text [{text: "example.com", link: "https://example.com"}] }.to_s
    annotation = PdfObjects.new(plain).of_type("/Annot").first
    assert_nil annotation["/StructParent"]
    assert_nil annotation["/Contents"]
  end

  def test_combined_documents_keep_each_link_in_its_structure
    linked = ->(name) do
      document = dejavu(Gamba.document(pdf: :ua, lang: "en", info: {Title: name}))
      document.text [{text: "#{name}'s page", link: "https://example.com/#{name}"}]
      document.to_s
    end
    objects = PdfObjects.new(Gamba.combine([linked.call("alice"), linked.call("bob")]))
    annotations = objects.of_type("/Annot")

    assert_nil objects.marked_content_problem
    assert_equal [1, 3], annotations.map { _1["/StructParent"] }.sort
    assert_equal %w[/Link /Link], annotations.map { objects.value(objects.parent_tree.fetch(_1["/StructParent"]))["/S"] }
  end

  def test_headers_footers_backgrounds_and_borders_are_artifacts
    reader = PdfObjects.new(report(**TAGGED))
    second = reader.content(reader.pages[1])

    assert_includes second, "/Artifact <</Type /Pagination /Subtype /Header>> BDC"
    assert_includes second, "/Artifact BMC"
    # The repeated header of the table and the decorated stack's background are drawn inside artifacts only.
    second.scan(%r{/Artifact BMC\n(.*?)EMC}m).flatten.each { |artifact| refute_match(/MCID/, artifact) }
  end

  # PDF/A's output intent changes how a viewer renders colours: each tagged document is compared with its untagged
  # level of PDF/A, none or 3b.
  def test_tagging_moves_no_pixel
    untagged = TAGGED.slice(:lang, :info)
    [[{pdf: :ua}, {}], [{pdf: :ua, pdf_a: :a}, {pdf_a: true}]].each do |tagged, plain|
      expected = pixels(report(**untagged, **plain))
      actual = pixels(report(**untagged, **tagged))

      assert_equal expected.size, actual.size, tagged.inspect
      assert expected == actual, "#{tagged.inspect} moves pixels"
    end
  end

  def test_an_untagged_document_is_written_as_before
    plain = Gamba.document { |document| document.text "Hello" }.to_s
    with_attributes = Gamba.document { |document| document.text "Hello", lang: "en" }.to_s

    assert_equal plain, with_attributes
    refute_includes plain, "StructTreeRoot"
  end

  def test_the_catalog_and_the_metadata_say_what_the_document_is
    reader = PdfObjects.new(report(**TAGGED))
    catalog = reader.catalog

    assert_equal({"/Marked" => true}, catalog["/MarkInfo"])
    assert_equal "u:en", catalog["/Lang"]
    assert reader.value(catalog["/ViewerPreferences"])["/DisplayDocTitle"]
    metadata = reader.stream(catalog["/Metadata"])
    assert_includes metadata, "<pdfaid:conformance>A</pdfaid:conformance>"
    assert_includes metadata, "<pdfuaid:part>1</pdfuaid:part>"
    assert_includes metadata, "<pdfaSchema:prefix>pdfuaid</pdfaSchema:prefix>"
  end

  def test_what_breaks_the_rules_raises_where_it_is_written
    assert_raises_with(Prawn::Errors::PdfUaViolation, /lang: "en"/) { Gamba.document(pdf: :ua, info: {Title: "Report"}) }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /Title/) { Gamba.document(pdf: :ua, lang: "en") }
    [" ", "\u3000", "\u200B", "\uFEFF\u2060", false, :Report, "\xFF".b, (+"Report \xFF").force_encoding(Encoding::UTF_8)].each do |title|
      assert_raises_with(Prawn::Errors::PdfUaViolation, /Title/) { Gamba.document(pdf: :ua, lang: "en", info: {Title: title}) }
    end
    assert Gamba.document(pdf: :ua, lang: "fr", info: {Title: "Résumé".encode(Encoding::ISO_8859_1)}).prawn.tagged?
    assert_raises_with(ArgumentError, /alt is "\u200B"/) { Gamba.document.image "#{DATA_DIRECTORY}/images/dice.png", alt: "\u200B" }
    # UTF-8 bytes, as File.binread reads them, are the alt's text; a title is given as text.
    binary_alt = dejavu(Gamba.document(**TAGGED)).tap { _1.image("#{DATA_DIRECTORY}/images/dice.png", alt: "R\xC3\xA9sum\xC3\xA9".b) }
    assert_equal "u:Résumé", structure(binary_alt.to_s)[:kids].first[:attributes]["/Alt"]
    assert_raises_with(Prawn::Errors::PdfUaViolation, /Title/) { Gamba.document(pdf: :ua, lang: "fr", info: {Title: "R\xC3\xA9sum\xC3\xA9".b}) }
    assert_raises_with(ArgumentError, /:ua is the only/) { Prawn::Document.new(pdf: :ub) }
    assert_raises_with(ArgumentError, /:a for PDF\/A-3a/) { Prawn::Document.new(pdf_a: :u) }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /standard PDF font/) { Gamba.document(**TAGGED.except(:pdf_a)) { _1.text "Hello" } }

    document = dejavu(Gamba.document(**TAGGED))
    assert_raises_with(Prawn::Errors::PdfUaViolation, /alternative text/) { document.image "#{DATA_DIRECTORY}/images/dice.png" }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /outside any tagged box/) { document.prawn.text "Untagged" }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /an h2 comes first/) { document.text "Details", role: :h2 }
    document.text "Report", role: :h1
    assert_raises_with(Prawn::Errors::PdfUaViolation, /an h3 follows an h1/) { document.text "Details", role: :h3 }
    assert_raises_with(Prawn::Errors::PdfAViolation, /PDF\/A-3a tags all content/) do
      dejavu(Gamba.document(pdf_a: :a, lang: "en")).prawn.stroke_horizontal_rule
    end
  end

  def test_a_decorative_image_needs_no_alternative_text
    document = dejavu(Gamba.document(**TAGGED))
    document.image "#{DATA_DIRECTORY}/images/dice.png", role: :artifact
    document.text "Hello"

    assert_valid "ua1", document.to_s
  end

  # A box that moves to the next page before drawing leaves nothing on the page it leaves: no empty sequence, and
  # no decoration around nothing.
  def test_a_decorated_stack_moving_to_the_next_page_leaves_its_page_as_untagged
    pdfs = [{pdf: :ua}, {}].map do |levels|
      document = dejavu(Gamba.document(lang: "en", info: {Title: "Report"}, **levels))
      # Two of the paragraph's three lines fit: leaving one widow, it moves whole.
      document.prawn.move_down(document.prawn.cursor - 36)
      document.stack(background: "dddddd", border_width: 1, padding: 2) { |stack| stack.text "word " * 36 }
      document.to_s
    end
    reader = PdfObjects.new(pdfs.first)

    assert_equal 2, reader.pages.size
    assert_nil reader.marked_content_problem
    refute_match(/\bre\b|BDC|BMC/, reader.content(reader.pages.first))
    assert_equal pixels(pdfs.last), pixels(pdfs.first)
  end

  def test_tables_in_a_figure_and_in_a_cell_are_tagged_validly
    document = dejavu(Gamba.document(**TAGGED))
    document.stack(role: :figure, alt: "Totals by customer") { |figure| figure.table([{name: "alice", total: "$1.00"}]) }
    document.table([{name: "alice", detail: [%w[a b], %w[c d]]}])
    pdf = document.to_s

    assert_nil PdfObjects.new(pdf).marked_content_problem
    assert_valid "ua1", pdf
    assert_valid "3a", pdf
  end

  def test_the_default_style_font_is_found_when_first_used_and_keeps_waiting_boxes_waiting
    document = Gamba.document(pdf_a: true)
    document.style :default, font: "DejaVu"
    document.register_font "DejaVu", normal: "#{DATA_DIRECTORY}/fonts/DejaVuSans.ttf", bold: "#{DATA_DIRECTORY}/fonts/DejaVuSans-Bold.ttf"
    document.table([{name: "alice"}])

    # Helvetica, Prawn's default, would raise PdfAViolation: the table is measured and drawn in DejaVu Sans.
    assert document.to_s.start_with?("%PDF")
    kept = Gamba.document { |plain| plain.text "Heading", keep_with_next: true }
    kept.style :default, size: 9
    assert kept.instance_variable_get(:@kept), "a style placed the box waiting for the next one"
  end

  def test_a_page_imported_from_pdf_2_0_leaves_a_pdf_ua_document_pdf_1_7
    data = DATA_DIRECTORY
    page = Prawn::Document.new do
      font "#{data}/fonts/DejaVuSans.ttf"
      text "Post"
    end.render.sub(/\A%PDF-\d\.\d/, "%PDF-2.0")
    document = dejavu(Gamba.document(**TAGGED.except(:pdf_a)))
    document.text "Report", role: :h1
    document.pdf_page(page, alt: "A post")
    pdf = document.to_s

    assert pdf.start_with?("%PDF-1.7\n")
    assert_valid "ua1", pdf
  end

  def test_lists_imported_pages_annotations_and_attribute_values_are_checked
    document = dejavu(Gamba.document(**TAGGED.except(:pdf_a)))
    assert_raises_with(Prawn::Errors::PdfUaViolation, /list item in a list/) { document.text "Alone", role: :list_item }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /only list items in a list/) do
      document.stack(role: :list) { |list| list.text "Not an item" }
    end
    helvetica = Prawn::Document.new { text "Letterhead" }.render
    assert_raises_with(Prawn::Errors::PdfUaViolation, /PDF\/UA embeds every font/) { document.pdf_page(helvetica, alt: "Letterhead") }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /outside any tagged box/) { document.prawn.make_cell("x").draw }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /no other annotation/) { document.prawn.link_annotation([0, 0, 10, 10], A: {S: :URI}) }
    assert_raises_with(ArgumentError, /alt is " "/) { document.image "#{DATA_DIRECTORY}/images/dice.png", alt: " " }
    assert_raises_with(ArgumentError, /language tag/) { Gamba.document.text "Bonjour", lang: :fr }
    assert_raises_with(ArgumentError, /language tag/) { Gamba.document(**TAGGED, lang: "en_US") }
    tagged_page = document.to_s
    assert_raises_with(Prawn::Errors::PdfUaViolation, /marked content of its own/) do
      dejavu(Gamba.document(**TAGGED)).pdf_page(tagged_page, alt: "A tagged page")
    end
    # Operators written against what surrounds them, as LibreOffice does after a dictionary.
    ["/P<</MCID 0>>BDC\nEMC", "/P<</MCID 0>>BDC[(a)]TJ EMC", "/Artifact BMC/GS1 gs EMC"].each do |marks|
      compact = Gamba.document.tap { _1.prawn.add_content(marks) }.to_s
      assert_raises_with(Prawn::Errors::PdfUaViolation, /marked content of its own/) do
        dejavu(Gamba.document(**TAGGED)).pdf_page(compact, alt: "A tagged page")
      end
    end
    assert_raises_with(Prawn::Errors::PdfUaViolation, /PDF\/UA metadata/) { Gamba.document(**TAGGED, info: {Title: "A\u0001B"}).to_s }
    refute Prawn::Document.new(pdf: false).tagged?
  end

  # Marked content is read operator by operator: in the forms a page draws too, not in strings, inline images or
  # optional content.
  def test_an_imported_page_is_refused_only_for_marked_content_of_its_own
    stamped = Prawn::Document.new(compress: true) do
      create_stamp("mark") { add_content("/P <</MCID 0>> BDC EMC") }
      stamp "mark"
    end.render
    assert_raises_with(Prawn::Errors::PdfUaViolation, /marked content of its own/) do
      dejavu(Gamba.document(**TAGGED)).pdf_page(stamped, alt: "A stamped page")
    end
    ["/OC /Layer1 BDC 0 0 m 1 1 l S EMC", "BT /F1 12 Tf (BDC BMC \\) BDC) Tj ET", "% BDC\nBI /W 1 /H 1 /BPC 8 /CS /G ID BDC EI",
      "/OC <</Type /OCMD /P /AnyOn /V true>> BDC EMC"].each do |content|
      page = Prawn::Document.new { add_content(content) }.render
      document = dejavu(Gamba.document(**TAGGED))
      document.pdf_page(page, alt: "A page")

      assert document.to_s.start_with?("%PDF"), content
    end
  end

  def test_a_rescued_element_leaves_no_empty_element_nor_heading_level
    document = dejavu(Gamba.document(**TAGGED))
    assert_raises(Prawn::Errors::CannotFit) { document.prawn.tag_structure(:H1) { raise Prawn::Errors::CannotFit } }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /before any h1/) { document.prawn.tag_structure(:H2) {} }
    document.text "Report", role: :h1
    objects = PdfObjects.new(document.to_s)

    assert_equal ["/H1"], objects.of_type("/StructElem").map { _1["/S"] }.grep("/H1")
  end

  def test_a_deleted_page_is_left_out_of_the_structure_tree
    document = dejavu(Gamba.document(**TAGGED))
    document.text "Alice"
    document.page_break
    document.text "Bob"
    document.prawn.start_new_page
    document.prawn.delete_page(1)
    objects = PdfObjects.new(document.to_s)

    pages = objects.pages
    assert_equal 2, pages.size
    references = objects.of_type("/StructElem").flat_map { Array(_1["/K"]) }.grep(Hash).map { _1["/Pg"] }
    assert_equal [pages.first], references
    assert_nil objects.marked_content_problem
  end

  def test_a_document_rendered_twice_writes_its_structure_and_metadata_once
    document = dejavu(Gamba.document(**TAGGED))
    document.text "Report", role: :h1
    first = PdfObjects.new(document.to_s)
    second = PdfObjects.new(document.to_s)

    %w[/StructTreeRoot /StructElem /Metadata].each { assert_equal first.of_type(_1).size, second.of_type(_1).size, _1 }
  end

  def test_the_default_family_is_loaded_only_when_used_and_unset_by_a_default_style_without_font
    document = Gamba.document(pdf_a: true)
    document.register_font "DejaVu", normal: "#{DATA_DIRECTORY}/fonts/DejaVuSans.ttf"
    document.style :default, font: "Body"
    document.prawn.font("DejaVu") { document.prawn.text "Alice" }
    document.register_font "Body", normal: "#{DATA_DIRECTORY}/fonts/DejaVuSans.ttf"
    document.text "Bob"

    assert document.to_s.start_with?("%PDF")
    document.style :default, size: 9
    assert_nil document.prawn.default_font_family
  end

  def test_a_tagged_source_with_no_page_chosen_tags_nothing
    alice = Prawn::Document.new { text "alice" }.render
    catalog = PdfObjects.new(Gamba.combine([alice, {pdf: tagged_pages("bob", 1), pages: []}])).catalog

    assert_nil catalog["/StructTreeRoot"]
    assert_nil catalog["/MarkInfo"]
    assert_nil catalog["/Lang"]
  end

  def test_combined_tagged_documents_keep_their_structure_and_drop_what_sat_on_pages_left_out
    alice = tagged_pages("alice", 2)
    bob = tagged_pages("bob", 3)

    combined = Gamba.combine([alice, {pdf: bob, pages: [3, 1]}])
    objects = PdfObjects.new(combined)
    tree = objects.value(objects.catalog["/StructTreeRoot"])
    walk = ->(kid) { ((element = objects.value(kid)).is_a?(Hash) && element["/Type"] == "/StructElem") ? [element, *Array(element["/K"]).flat_map { walk.call(_1) }] : [] }
    elements = tree["/K"].flat_map { walk.call(_1) }

    assert_nil objects.marked_content_problem
    assert_equal({"/Marked" => true}, objects.catalog["/MarkInfo"])
    assert_equal 2, tree["/K"].size
    assert_equal %w[/Document /Document /H1 /H1 /H1 /H1 /P /P /P /P], elements.map { _1["/S"] }.sort
    assert_equal [0, 1, 2, 3], objects.pages.map { objects.value(_1)["/StructParents"] }
    headings = elements.select { _1["/S"] == "/H1" }.map { |heading| objects.pages.index(Array(heading["/K"]).find { _1.is_a?(Hash) }&.fetch("/Pg")) }
    assert_equal [0, 1, 2, 3], headings.sort
  end

  def test_a_combined_source_in_another_language_keeps_it
    combined = Gamba.combine([tagged_pages("alice", 1), tagged_pages("bob", 1, lang: "fr"), tagged_pages("carol", 1)])
    objects = PdfObjects.new(combined)
    tree = objects.value(objects.catalog["/StructTreeRoot"])

    assert_equal "u:en", objects.catalog["/Lang"]
    assert_equal [nil, "u:fr", nil], tree["/K"].map { objects.value(_1)["/Lang"] }
    assert_nil objects.marked_content_problem
  end

  def test_combined_sources_mapping_a_custom_type_to_different_roles_keep_their_own
    combined = Gamba.combine([custom_role_pdf(:P, "alice"), custom_role_pdf(:H2, "bob"), custom_role_pdf(:P, "carol")])
    objects = PdfObjects.new(combined)
    tree = objects.value(objects.catalog["/StructTreeRoot"])

    assert_equal({"/Note" => "/P", "/Note_2" => "/H2"}, objects.value(tree["/RoleMap"]))
    assert_equal %w[/Note /Note_2 /Note], tree["/K"].map { objects.value(_1)["/S"] }
  end

  def test_combined_pdf_ua_documents_pass_pdf_ua_1_titled_as_the_first
    linked = dejavu(Gamba.document(pdf: :ua, lang: "en", info: {Title: "carol"}))
    linked.text [{text: "carol's page", link: "https://example.com/carol"}]
    sources = [tagged_pages("Alice’s report & notes", 2), {pdf: tagged_pages("bob", 3), rotate: 90}, linked.to_s]
    combined = Gamba.combine(sources)
    reader = PdfObjects.new(combined)

    assert_equal "u:Alice’s report & notes", reader.info["/Title"]
    assert_includes reader.metadata, "<rdf:li xml:lang=\"x-default\">Alice’s report &amp; notes</rdf:li>"
    assert_valid "ua1", combined
    # Its headings' bookmarks would read in English.
    assert_nil PdfObjects.new(Gamba.combine([sources.first, tagged_pages("bob", 1, lang: "fr")])).info["/Title"]
  end

  # A page moved to a new size keeps the claim: the clip around it paints nothing, so needs no tag.
  def test_pdf_ua_documents_combined_to_a_page_size_pass_pdf_ua_1
    combined = Gamba.combine([tagged_pages("alice", 2), tagged_pages("bob", 1)], page_size: "A4", orientation: :landscape)

    assert_equal "u:alice", PdfObjects.new(combined).info["/Title"]
    assert_valid "ua1", combined
  end

  # Pages picked prune and reorder the structure, which can break what PDF/UA asks of tables, lists and headings.
  def test_pages_picked_or_split_stay_tagged_but_claim_nothing
    pdf = tagged_pages("alice", 2)
    [Gamba.combine([{pdf:, pages: [1]}]), Gamba.combine([{pdf:, pages: [2, 1]}]), *Gamba.split(pdf)].each do |part|
      reader = PdfObjects.new(part)

      assert_nil reader.info["/Title"]
      refute_empty reader.value(reader.catalog["/StructTreeRoot"])["/K"]
    end
    assert_equal "u:alice", PdfObjects.new(Gamba.combine([{pdf:, pages: [1, 2]}])).info["/Title"]
  end

  def test_an_untagged_source_or_one_claiming_no_pdf_ua_leaves_the_combined_file_claiming_nothing
    untagged_claiming = Prawn::Document.new(info: {Title: "dave"}) do |pdf|
      pdf.instance_variable_get(:@root).data[:Metadata] = pdf.ref!({Type: :Metadata, Subtype: :XML}, xmp_packet(PDF_UA_DESCRIPTION).b)
      pdf.text "dave"
    end
    [Prawn::Document.new { text "dave" }.render, untagged_claiming.render, custom_role_pdf(:P, "dave")].each do |other|
      catalog = PdfObjects.new(Gamba.combine([tagged_pages("alice", 1), other])).catalog

      assert_equal({"/Marked" => true}, catalog["/MarkInfo"])
      assert_nil catalog["/Metadata"]
      assert_nil catalog["/ViewerPreferences"]
    end
  end

  def test_a_source_claims_pdf_ua_by_its_xmp_part_in_the_pdf_ua_namespace_and_is_titled_from_its_xmp_without_one
    titled = ->(xmp, **info) { PdfObjects.new(Gamba.combine([custom_role_pdf(:P, "alice", info:, xmp:)])).info["/Title"] }
    dc_title = '<dc:title xmlns:dc="http://purl.org/dc/elements/1.1/"><rdf:Alt><rdf:li xml:lang="de">Bericht</rdf:li><rdf:li xml:lang="x-default">alice &amp; bob</rdf:li></rdf:Alt></dc:title>'
    claims = {
      "an element" => %(<rdf:Description rdf:about="" xmlns:ua="http://www.aiim.org/pdfua/ns/id/"><ua:part> 1 </ua:part>#{dc_title}</rdf:Description>),
      "an attribute" => %(<rdf:Description rdf:about="" xmlns:pdfuaid="http://www.aiim.org/pdfua/ns/id/" pdfuaid:part="1">#{dc_title}</rdf:Description>),
      "the document named" => %(<rdf:Description rdf:about="uuid:alice" xmlns:pdfuaid="http://www.aiim.org/pdfua/ns/id/" pdfuaid:part="1"/><rdf:Description rdf:about="uuid:alice">#{dc_title}</rdf:Description>)
    }
    none = {
      # XMP Part 1 §7.4: the descriptions of a packet all name the same resource, the document.
      "another resource" => %(<rdf:Description rdf:about="https://example.com/bob.pdf" xmlns:pdfuaid="http://www.aiim.org/pdfua/ns/id/" pdfuaid:part="1"/><rdf:Description rdf:about="">#{dc_title}</rdf:Description>),
      "a comment" => %(<!-- <pdfuaid:part>1</pdfuaid:part> --><rdf:Description rdf:about="">#{dc_title}</rdf:Description>),
      "another namespace" => %(<rdf:Description rdf:about="" xmlns:pdfuaid="http://example.com/ns/"><pdfuaid:part>1</pdfuaid:part>#{dc_title}</rdf:Description>),
      "another part" => %(<rdf:Description rdf:about="" xmlns:pdfuaid="http://www.aiim.org/pdfua/ns/id/"><pdfuaid:part>2</pdfuaid:part>#{dc_title}</rdf:Description>),
      "no XML" => "<rdf:Description <pdfuaid:part>1</pdfuaid:part>"
    }

    claims.each do |form, description|
      assert_equal "u:alice & bob", titled.call(xmp_packet(description)), form
      assert_equal "u:Report", titled.call(xmp_packet(description), Title: "Report"), form
    end
    none.each { |form, description| assert_nil titled.call(xmp_packet(description)), form }
  end

  def test_a_title_in_pdf_doc_encoding_is_read_as_it_means
    title = PDF::Core::LiteralString.new("\x8Dalice\x8E \x85 \x18 caf\xE9 \xA0".b)
    combined = Gamba.combine([custom_role_pdf(:P, "alice", info: {Title: title}, xmp: xmp_packet(PDF_UA_DESCRIPTION))])
    reader = PdfObjects.new(combined)

    assert_equal "u:\u201Calice\u201D \u2013 \u02D8 caf\u00E9 \u20AC", reader.info["/Title"]
    assert_includes reader.metadata, "\u201Calice\u201D \u2013 \u02D8 caf\u00E9 \u20AC"
  end

  def test_a_title_in_utf_8_reads_as_utf_8_and_one_that_does_not_decode_gives_way_to_the_xmp_title
    dc_title = %(<dc:title xmlns:dc="http://purl.org/dc/elements/1.1/"><rdf:Alt><rdf:li xml:lang="x-default">alice</rdf:li></rdf:Alt></dc:title>)
    xmp = xmp_packet(PDF_UA_DESCRIPTION.sub("/>", ">#{dc_title}</rdf:Description>"))
    titled = ->(title) { PdfObjects.new(Gamba.combine([custom_role_pdf(:P, "alice", info: {Title: PDF::Core::LiteralString.new(title.b)}, xmp:)])).info["/Title"] }

    assert_equal "u:Caf\u00E9", titled.call("\xEF\xBB\xBFCaf\xC3\xA9")
    assert_equal "u:alice", titled.call("\xFE\xFF\x00\x41\x00")
    assert_equal "u:alice", titled.call("\xFE\xFF\xD8\x00")
    assert_equal "u:alice", titled.call("\xEF\xBB\xBFCaf\xE9")
  end

  def test_metadata_that_cannot_be_read_safely_claims_nothing_and_combines
    nested = "#{"<a>" * 10_000}<pdfuaid:part>1</pdfuaid:part>#{"</a>" * 10_000}"
    deep = xmp_packet(%(<rdf:Description rdf:about="" xmlns:pdfuaid="http://www.aiim.org/pdfua/ns/id/">#{nested}</rdf:Description>))
    entities = (1..9).map { %(<!ENTITY e#{_1} "#{"&e#{_1 - 1};" * 10}">) }.join
    dc_title = %(<dc:title xmlns:dc="http://purl.org/dc/elements/1.1/"><rdf:Alt><rdf:li>&e9;</rdf:li></rdf:Alt></dc:title>)
    bomb = xmp_packet(PDF_UA_DESCRIPTION.sub("/>", ">#{dc_title}</rdf:Description>"))
      .sub("<x:xmpmeta", %(<!DOCTYPE x:xmpmeta [<!ENTITY e0 "alice">#{entities}]><x:xmpmeta))
    long_title = %(<dc:title xmlns:dc="http://purl.org/dc/elements/1.1/"><rdf:Alt><rdf:li>#{"&amp;" * 10_300}</rdf:li></rdf:Alt></dc:title>)
    sources = {
      "nested 10,000 deep" => custom_role_pdf(:P, "alice", info: {Title: "alice"}, xmp: deep),
      "a title expanding too far" => custom_role_pdf(:P, "alice", xmp: xmp_packet(PDF_UA_DESCRIPTION.sub("/>", ">#{long_title}</rdf:Description>"))),
      "an entity bomb" => custom_role_pdf(:P, "alice", info: {Title: "alice"}, xmp: bomb),
      "an unsupported filter" => custom_role_pdf(:P, "alice", info: {Title: "alice"}, xmp: xmp_packet(PDF_UA_DESCRIPTION), metadata: {Filter: :ASCIIHexDecode}),
      "damaged Flate" => custom_role_pdf(:P, "alice", info: {Title: "alice"}, xmp: "http://www.aiim.org/pdfua/ns/id/ damaged", metadata: {Filter: :FlateDecode})
    }

    sources.each do |form, pdf|
      Timeout.timeout(10) { assert_nil PdfObjects.new(Gamba.combine([pdf])).info["/Title"], form }
    end
  end

  # Each role of a long chain is read once, however many elements name it.
  def test_a_long_chain_of_roles_is_read_quickly
    chain = {Note: :R0, **(0...4000).to_h { [:"R#{_1}", :"R#{_1 + 1}"] }, R4000: :P}
    kids = ->(element, pdf) { Array.new(400) { pdf.ref!(element.data.dup) } }
    pdf = custom_role_pdf(:P, "alice", info: {Title: "alice"}, xmp: xmp_packet(PDF_UA_DESCRIPTION), tree: {RoleMap: chain}, kids:)

    Timeout.timeout(5) { assert_equal "u:alice", PdfObjects.new(Gamba.combine([pdf])).info["/Title"] }
  end

  # On a cycle of roles each one stands for the role before it, whichever element names the cycle first.
  def test_a_cycle_of_roles_reads_the_same_in_any_order
    {
      {Note: :H, H: :Note} => [:H, :Note],
      {Note: :R0, R0: :H, H: :Note} => [:H, :Note],
      {A: :B, B: :H, H: :B} => [:H, :A]
    }.each do |role_map, types|
      kids = ->(element, pdf) { types.map { pdf.ref!(element.data.merge(S: _1)) } }
      pdf = custom_role_pdf(:P, "alice", info: {Title: "alice"}, xmp: xmp_packet(PDF_UA_DESCRIPTION), tree: {RoleMap: role_map}, kids:)

      assert_nil PdfObjects.new(Gamba.combine([pdf])).info["/Title"], role_map.inspect
    end
  end

  # Past what the file may decode, the reader refuses the file, whichever stream it was reading.
  def test_metadata_inflating_past_what_the_file_may_decode_refuses_the_file
    bomb = Zlib::Deflate.deflate(xmp_packet(PDF_UA_DESCRIPTION) + " " * 2_000_000)
    pdf = custom_role_pdf(:P, "alice", info: {Title: "alice"}, xmp: bomb, metadata: {Filter: :FlateDecode})

    assert_raises(Gamba::PDF::Core::Reader::LimitExceeded) { Gamba.combine([pdf]) }
  end

  def test_a_structure_not_carried_over_whole_claims_nothing
    source = ->(role = :P, **options) { custom_role_pdf(role, "alice", info: {Title: "alice"}, xmp: xmp_packet(PDF_UA_DESCRIPTION), **options) }
    titled = ->(*sources) { PdfObjects.new(Gamba.combine(sources)).info["/Title"] }

    assert_equal "u:alice", titled.call(source.call, source.call)
    assert_nil titled.call({pdf: source.call, pages: [1, 1]})
    assert_nil titled.call(source.call(tree: {ClassMap: {Wide: {O: :Layout, Width: 400}}}))
    assert_nil titled.call(source.call(tree: {IDTree: {Names: [PDF::Core::LiteralString.new("TH_1"), {}]}}))
    # An ID without an ID tree is not merged either: PDF/UA asks a Note's to be unique.
    with_id = ->(element, _pdf) { [element.tap { _1.data[:ID] = PDF::Core::LiteralString.new("n1") }] }
    assert_nil titled.call(source.call(:Note, kids: with_id))
    assert_nil titled.call(source.call(:H), source.call(:H1))
    # A language given on elements only: the merged catalog, its title and the later sources' outlines would have none.
    assert_nil titled.call(source.call(lang: nil))
    assert_nil titled.call(source.call, source.call(lang: nil))
    assert_nil titled.call(source.call(lang: PDF::Core::ByteString.new("\xFE\xFF\x00 ".b)))
    # Bookmarks name no language of their own: a later source's would read in the first source's.
    bookmarked = lambda do |element, pdf|
      pdf.outline.define { section("Sommaire", destination: 1) }
      [element]
    end
    assert_equal "u:alice", titled.call(source.call, source.call(kids: bookmarked))
    assert_nil titled.call(source.call, source.call(kids: bookmarked, lang: "fr"))
    # A language tag reads the same in any encoding or case.
    assert_equal "u:alice", titled.call(source.call(lang: "en-US"), source.call(kids: bookmarked, lang: PDF::Core::LiteralString.new("en-us")))
    # A key no page or annotation copied holds, such as a form XObject's, would point nowhere.
    assert_nil titled.call(source.call(parents: ->(element) { [0, [element], 1, [element]] }))
    # Empty cells go, which would move "$2.00" under the name column.
    table = dejavu(Gamba.document(pdf: :ua, lang: "en", info: {Title: "alice"}))
    table.table([{name: "alice", total: ""}, {name: "", total: "$2.00"}])

    assert_nil titled.call(table.to_s)
  end

  # An annotation listed on two pages, or copied with a page taken twice, is renumbered once and keeps its element.
  def test_an_annotation_listed_on_two_pages_keeps_its_element
    link = nil
    kids = lambda do |element, pdf|
      annotation = pdf.ref!(Type: :Annot, Subtype: :Link, Rect: [0, 0, 10, 10], Contents: PDF::Core::LiteralString.new("example.com"), A: {S: :URI, URI: PDF::Core::LiteralString.new("https://example.com")}, StructParent: 2)
      link = pdf.ref!(Type: :StructElem, S: :Link, P: element.data[:P], Pg: pdf.state.page.dictionary, K: {Type: :OBJR, Obj: annotation})
      annotations = pdf.ref!([annotation])
      pdf.state.page.dictionary.data[:Annots] = annotations
      pdf.start_new_page
      pdf.state.page.dictionary.data.update(Annots: annotations, StructParents: 1)
      [element, link]
    end
    pdf = custom_role_pdf(:P, "alice", info: {Title: "alice"}, xmp: xmp_packet(PDF_UA_DESCRIPTION), kids:, parents: ->(element) { [0, [element], 1, [], 2, link] })
    linked = dejavu(Gamba.document(pdf: :ua, lang: "en", info: {Title: "bob"}))
    linked.text [{text: "bob's page", link: "https://example.com/bob"}]

    [Gamba.combine([pdf]), Gamba.combine([tagged_pages("carol", 1), {pdf: linked.to_s, pages: [1, 1]}])].each do |combined|
      objects = PdfObjects.new(combined)
      annotations = objects.of_type("/Annot")
      element = objects.value(objects.parent_tree.fetch(annotations.first["/StructParent"]))

      assert_equal 1, annotations.size
      assert_kind_of Hash, element
      assert_equal "/Link", element["/S"]
    end
  end

  # ISO 32000-1 §14.7.2: an element's kids, the root's included, are an array, direct or indirect, or a single kid.
  def test_a_structure_whose_kids_are_one_element_or_an_indirect_array_comes_over_whole
    kids = ->(element, pdf) { pdf.ref!(Type: :StructElem, S: :Document, K: pdf.ref!([element])) }
    reader = PdfObjects.new(Gamba.combine([custom_role_pdf(:P, "alice", info: {Title: "alice"}, xmp: xmp_packet(PDF_UA_DESCRIPTION), kids:)]))
    document = reader.value(reader.value(reader.catalog["/StructTreeRoot"])["/K"].first)

    assert_equal "/Document", document["/S"]
    assert_equal ["/Note"], document["/K"].map { reader.value(_1)["/S"] }
    assert_equal "u:alice", reader.info["/Title"]
  end

  # A decoration within an artifact is moved beneath what the artifact holds on each page: it is an artifact too.
  def test_a_stack_header_drawn_again_on_the_next_pages_is_an_artifact_read_once
    document = dejavu(Gamba.document(**TAGGED))
    document.stack(header: true, background: "eeeeee") do |stack|
      stack.text "Prices", role: :h1
      stack.stack { |rows| 120.times { |index| rows.row { _1.text "row #{index}", role: :p } } }
      stack.text "A quarterly report gathers sales figures from every region. " * 120
      stack.table(Array.new(80) { {name: "alice #{_1}", total: "$#{_1 * 3}.00"} })
    end
    pdf = document.to_s
    reader = PdfObjects.new(pdf)
    headings = []
    walk(structure(pdf)) { headings << _1 if _1[:type] == "H1" }

    assert_operator reader.pages.size, :>, 1
    assert_equal [[1]], headings.map { |heading| heading[:content].map(&:first) }
    assert_includes reader.content(reader.pages[1]), "/Artifact <</Type /Pagination /Subtype /Header>> BDC"
    assert_nil reader.marked_content_problem
    assert_valid "ua1", pdf
  end

  def test_a_decorated_stack_within_an_artifact_stays_an_artifact
    document = dejavu(Gamba.document(**TAGGED))
    document.stack(role: :artifact) do |artifact|
      artifact.text "Draft"
      artifact.stack(border_width: 1) { |stack| stack.text "word " * 900 }
    end
    pdf = document.to_s

    assert_nil PdfObjects.new(pdf).marked_content_problem
    assert_valid "ua1", pdf
  end

  private

  # An XMP packet around the rdf:Description given.
  def xmp_packet(description)
    %(<?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?><x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">#{description}</rdf:RDF></x:xmpmeta><?xpacket end="w"?>)
  end

  # A one-page tagged PDF whose single element is of the custom type /Note, mapped to the role given, with the XMP
  # packet given as its metadata; kids gives the root's kids from that element, parents the parent tree's numbers,
  # lang the catalog's language.
  def custom_role_pdf(role, text, info: {}, xmp: nil, metadata: {}, tree: {}, kids: ->(element, _pdf) { [element] }, parents: ->(element) { [0, [element]] }, lang: "en")
    Prawn::Document.new(info:) do |pdf|
      pdf.instance_variable_get(:@root).data[:Metadata] = pdf.ref!({Type: :Metadata, Subtype: :XML, **metadata}, xmp.b) if xmp
      pdf.add_content "/Note <</MCID 0>> BDC"
      pdf.text text
      pdf.add_content "EMC"
      page = pdf.state.page.dictionary
      root = pdf.ref!(Type: :StructTreeRoot, RoleMap: {Note: role})
      element = pdf.ref!(Type: :StructElem, S: :Note, P: root, Pg: page, K: 0)
      root.data.update(K: kids.call(element, pdf), ParentTree: pdf.ref!(Nums: parents.call(element)), ParentTreeNextKey: 1, **tree)
      page.data[:StructParents] = 0
      pdf.instance_variable_get(:@root).data.update({StructTreeRoot: root, MarkInfo: {Marked: true}, Lang: lang}.compact) # the catalog
    end.render
  end

  def tagged_pages(name, count, lang: "en")
    document = dejavu(Gamba.document(pdf: :ua, lang:, info: {Title: name}))
    count.times do |index|
      document.page_break unless index.zero?
      document.text "#{name} heading #{index}", role: :h1
      document.text "#{name} paragraph #{index}"
    end
    document.to_s
  end

  def report(**options)
    document = dejavu(Gamba.document(**options))
    document.header { |stack, page| stack.text "Quarterly report, page #{page.number} of #{page.total}" }
    document.text "Quarterly report", role: :h1
    document.text "Introduction", role: :h2
    document.text "A quarterly report gathers sales figures from every region. " * 120
    document.stack(role: :list) do |list|
      list.text "Sales grew in every region.", role: :list_item
      list.stack(role: :list_item) { |item| item.text "Costs fell, as planned." }
    end
    document.stack(background: "eeeeee", border_width: 1, padding: 8) { |stack| stack.text "A boxed summary. " * 200 }
    document.image "#{DATA_DIRECTORY}/images/dice.png", width: 100, alt: "Two dice"
    document.table(Array.new(80) { {name: "alice #{_1}", total: "$#{_1 * 3}.00"} }, stripes: %w[ffffff eeeeee])
    document.text ["Merci de votre ", {text: "lecture", link: "https://example.com/merci"}, "."], lang: "fr"
    document.to_s
  end

  # Lines that wrap on spaces, break on newlines, end exactly on a space or a newline, or cut a word.
  def word_breaks(**options)
    document = dejavu(Gamba.document(**options))
    exact = document.prawn.width_of("Exactly")
    document.stack(width: 90) do |narrow|
      narrow.text "Covered products are listed on the vendor's site and in its terms of sale."
      narrow.text "Wikke 7\n1422 MZ\n\nNetherlands"
      narrow.text "A centred line wraps in the middle of the box.", align: :center
      narrow.text "A right-aligned line wraps on the right side.", align: :right
      narrow.text "A justified line wraps and spreads its words.", align: :justify
      narrow.text ["See ", {text: "the terms of sale of the shop", link: "https://example.com/terms", underline: true}, "."]
      narrow.stack(width: 40) { _1.text "Hyphenation cuts a language word", hyphenate: "en" }
      narrow.text "Buy at a well-known shop"
      narrow.text "Supercalifragilisticexpialidocious"
      narrow.text "Pneumonoultramicroscopicsilicovolcanoconiosis", hyphenate: false
      document.prawn.text_direction(:rtl)
      narrow.text "שלום עולם, מה שלומך היום?"
      document.prawn.text_direction(:ltr)
    end
    document.stack(width: exact) do |exactly|
      exactly.text "Exactly Next"
      exactly.text "Fitting\nNext"
    end
    document.table([{name: "alice", total: "Remise exceptionnelle\nUitzonderlijke korting"}, {name: "A cell of the table wraps", total: "1"}],
      columns: {name: {width: 80}, total: {}})
    document.to_s
  end

  # What a screen reader reads of the structure tree, as poppler extracts it.
  def structure_text(pdf)
    Gamba::PdfCheck.with_path(pdf) do |path|
      output, status = Open3.capture2("pdfinfo", "-struct-text", path)
      assert status.success?
      output.force_encoding(Encoding::UTF_8).scan(/"(.*)"$/).join
    end
  end

  def dejavu(document)
    document.register_font "DejaVu", normal: "#{DATA_DIRECTORY}/fonts/DejaVuSans.ttf", bold: "#{DATA_DIRECTORY}/fonts/DejaVuSans-Bold.ttf"
    document.style :default, font: "DejaVu"
    # What PDF/A and PDF/UA documents do on their own, for untagged ones to be drawn alike.
    document.prawn.font("DejaVu")
    document
  end

  def assert_valid(flavour, pdf)
    require_verapdf

    assert_nil Gamba::PdfCheck.pdf_a_failure(pdf, flavour:)
  end

  def assert_raises_with(error, message, &)
    raised = assert_raises(error, &)
    assert_match message, raised.message
  end

  def pixels(pdf, resolution: 36)
    Gamba::PdfCheck.with_path(pdf) do |path|
      Dir.mktmpdir do |directory|
        system("mutool", "draw", "-q", "-r", resolution.to_s, "-o", File.join(directory, "%03d.png"), path, exception: true)
        Dir[File.join(directory, "*.png")].sort.map { File.binread(_1) }
      end
    end
  end

  # The structure tree as nested hashes: each element's type, attributes, kids, and content as [page number, MCID].
  def structure(pdf)
    reader = PdfObjects.new(pdf)
    root = reader.value(reader.catalog["/StructTreeRoot"])
    element(reader, reader.value(root["/K"]).first)
  end

  def element(reader, reference)
    dictionary = reader.value(reference)
    kids = Array(dictionary["/K"]).map { reader.value(_1) }
    {
      type: dictionary["/S"].delete_prefix("/"),
      attributes: dictionary.except("/K", "/P", "/S", "/Type"),
      kids: Array(dictionary["/K"]).zip(kids).filter_map { |kid, value| element(reader, kid) if value["/Type"] == "/StructElem" },
      content: kids.select { _1["/Type"] == "/MCR" }.map { [reader.pages.index(_1["/Pg"]) + 1, _1["/MCID"]] }
    }
  end

  def link_objects(objects)
    objects.of_type("/StructElem").select { _1["/S"] == "/Link" }
  end

  # The first page where a sequence with an MCID opens inside another one, nil when none does.
  def nested_tagged_sequence(objects)
    objects.pages.each_with_index do |page, index|
      open = []
      objects.content(page).each_line(chomp: true) do |line|
        if line.end_with?("BDC", "BMC")
          tagged = line.include?("MCID")
          return "page #{index + 1}: #{line}" if tagged && open.include?(true)

          open << tagged
        elsif line == "EMC"
          open.pop
        end
      end
    end
    nil
  end

  def walk(element, &block)
    yield element
    element[:kids].each { walk(_1, &block) }
  end
end
