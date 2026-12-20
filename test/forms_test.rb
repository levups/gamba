# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "open3"
require "gamba/prawn"
require_relative "support/pdf_objects"
require_relative "../bench/native_bench"

# Form fields a reader fills in: read back by qpdf as a viewer's form would see them, and drawn by their own
# appearances, which MuPDF and Poppler both show.
class FormsTest < Minitest::Test
  def test_fields_read_back_with_their_kind_value_flags_and_options
    fields = acro_form_fields(order_form).to_h { [_1["fullname"], _1] }

    assert_equal %w[name notes code secret agree news size country colour Prénom], fields.keys
    assert_equal ["/Tx", "u:Alice Martin", 0], fields["name"].values_at("fieldtype", "value", "fieldflags")
    assert_equal [Gamba::Forms::MULTILINE, Gamba::Forms::COMB, Gamba::Forms::PASSWORD], fields.values_at("notes", "code", "secret").map { _1["fieldflags"] }
    assert_nil fields["secret"]["value"]
    assert_equal ["/Yes", "/Off", "/m"], fields.values_at("agree", "news", "size").map { _1["value"] }
    assert_equal Gamba::Forms::RADIO | Gamba::Forms::NO_TOGGLE_TO_OFF, fields["size"]["fieldflags"]
    assert_equal [["France", "Belgique", "Suisse"], "u:Belgique"], fields["country"].values_at("choices", "value")
    assert_equal "u:Zoë", fields["Prénom"]["value"]
  end

  def test_each_viewer_draws_the_values_from_the_fields_own_appearances
    path = write(order_form)

    [Open3.capture2("mutool", "draw", "-q", "-F", "txt", "-o", "-", path, "1").first, Open3.capture2("pdftotext", path, "-").first].each do |text|
      ["Alice Martin", "Second", "*******", "Belgique", "Green", "Zoë"].each { assert_includes text, _1 }
      refute_includes text, "hunter2"
    end
  end

  def test_radio_buttons_refuse_the_reserved_off_state_before_adding_widgets
    document = Prawn::Document.new
    ["Off", :Off].each do |reserved|
      assert_raises(ArgumentError) { document.radio_buttons "plan", buttons: {"Pro" => [60, 500], reserved => [20, 500]}, selected: reserved }
    end
    document.radio_buttons "plan", buttons: {"Pro" => [60, 500], "off" => [20, 500]}, selected: "off"

    assert_equal ["/off"], acro_form_fields(document.render).map { _1["value"] }.uniq
  end

  def test_a_check_box_and_radio_buttons_have_an_appearance_for_each_state
    objects = qpdf_objects(order_form)
    widgets = objects.values.filter_map { _1["value"] }.select { _1["/Subtype"] == "/Widget" }
    agree = widgets.find { _1["/T"] == "u:agree" }
    buttons = widgets.select { _1.key?("/Parent") }

    assert_equal ["/Yes", %w[/Off /Yes]], [agree["/AS"], agree["/AP"]["/N"].keys.sort]
    assert_equal [%w[/Off /s], %w[/Off /m], %w[/Off /l]], buttons.map { _1["/AP"]["/N"].keys.sort }
    assert_equal %w[/Off /m /Off], buttons.map { _1["/AS"] }
  end

  def test_what_a_field_cannot_hold_or_a_standard_forbids_raises
    document = Prawn::Document.new
    assert_raises(Prawn::Errors::IncompatibleStringEncoding) { document.text_field "name", at: [0, 700], width: 100, height: 20, value: "Ελένη" }
    assert_raises(ArgumentError) { document.text_field "code", at: [0, 700], width: 100, height: 20, comb: true }
    assert_raises(ArgumentError) { document.text_field "code", at: [0, 700], width: 100, height: 20, value: "123456", max_length: 5 }
    [0, -2, 2.5, "5"].each do |max_length|
      assert_raises(ArgumentError) { document.text_field "code", at: [0, 700], width: 100, height: 20, comb: true, max_length: }
    end
    assert_raises(ArgumentError) { document.text_field "", at: [0, 700], width: 100, height: 20 }
    assert_raises(ArgumentError) { document.radio_buttons "size", buttons: {"s" => [0, 0]}, selected: "xl" }
    assert_raises(ArgumentError) { document.choice_field "country", at: [0, 700], width: 100, height: 20, options: %w[France], value: "Spain" }
    assert_raises(Prawn::Errors::PdfAViolation) { Prawn::Document.new(pdf_a: true).text_field "name", at: [0, 700], width: 100, height: 20, value: "Alice" }
    assert_raises(Prawn::Errors::PdfUaViolation) { Gamba.document(pdf: :ua, lang: "en", info: {Title: "Order"}).prawn.check_box "agree", at: [0, 700] }
    assert_raises(ArgumentError) { document.check_box "agree", at: [0, 700], tooltip: 42 }
    refute_includes Open3.capture2("qpdf", "--qdf", "--object-streams=disable", write(document.render), "-").first.b, "/Widget"
  end

  def test_a_tagged_form_reads_each_widget_in_a_form_element_named_by_its_tooltip
    pdf = tagged_form.to_s
    objects = PdfObjects.new(pdf)
    widgets = objects.of_type("/Annot")
    forms = objects.of_type("/StructElem").select { _1["/S"] == "/Form" }

    assert_equal 5, widgets.size
    assert_equal widgets, forms.map { |form| objects.value(form["/K"].fetch(0).then { objects.value(_1) }["/Obj"]) }
    assert_equal forms, widgets.map { objects.value(objects.parent_tree.fetch(_1["/StructParent"])) }
    assert_equal({"name" => "Your name", "agree" => "I agree to the terms", "size" => "Size", "country" => "Country"}, tooltips(pdf))
    assert_equal "/S", objects.value(objects.pages.first)["/Tabs"]
    assert_nil objects.marked_content_problem
    assert_valid_pdf_ua pdf
  end

  def test_the_form_element_sits_where_the_field_is_placed_among_the_content
    structure = PdfObjects.new(tagged_form.to_s).then do |objects|
      document = objects.value(objects.value(objects.catalog["/StructTreeRoot"])["/K"].first)
      document["/K"].map { objects.value(_1)["/S"] }
    end

    assert_equal %w[/H1 /P /Form /Form /P /Form /Form /Form], structure
  end

  def test_prawns_calls_tag_their_fields_too
    document = Gamba.document(pdf: :ua, lang: "en", info: {Title: "Order"})
    dejavu(document)
    document.text "Order", role: :h1
    document.prawn.text_field "name", at: [0, 600], width: 200, height: 20, tooltip: "Your name"
    document.prawn.radio_buttons "size", buttons: {"s" => [0, 560], "m" => [20, 560]}, tooltip: "Size"
    pdf = document.to_s

    assert_equal 3, PdfObjects.new(pdf).of_type("/StructElem").count { _1["/S"] == "/Form" }
    assert_equal({"name" => "Your name", "size" => "Size"}, tooltips(pdf))
    assert_valid_pdf_ua pdf
  end

  def test_a_tagged_field_needs_a_tooltip_and_a_place_among_the_content
    ua = -> { dejavu(Gamba.document(pdf: :ua, lang: "en", info: {Title: "Order"})) }

    assert_raises_with(Prawn::Errors::PdfUaViolation, /tooltip/) { ua.call.text_field "name" }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /tooltip/) { ua.call.prawn.radio_buttons "size", buttons: {"s" => [0, 500]}, tooltip: " " }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /tooltip/) { ua.call.radio_button "size", value: "s" }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /artifact or a figure/) { ua.call.stack(role: :artifact) { _1.check_box "agree", tooltip: "Agree" } }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /artifact or a figure/) { ua.call.tap { |d| d.footer { _1.text_field "initials", tooltip: "Initials" } }.to_s }
    repeated = ua.call.tap { |d| d.text "Order", role: :h1 }
    repeated.prawn.repeat(:all, dynamic: true) { repeated.prawn.text_field "initials", at: [0, 50], width: 50, height: 20, tooltip: "Initials" }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /by a repeater/) { repeated.to_s }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /list items/) { ua.call.stack(role: :list) { _1.check_box "agree", tooltip: "Agree" } }
    assert_raises_with(Prawn::Errors::PdfUaViolation, /Helvetica/) { Gamba.document(pdf: :ua, lang: "en", info: {Title: "Order"}).text_field "name", tooltip: "Name", value: "Alice" }

    [{}, {background: "eeeeee"}, {keep_together: true}].each do |options|
      assert_raises_with(Prawn::Errors::PdfUaViolation, /stack's header .* the field "all"/) do
        ua.call.stack(header: true, **options) do |stack|
          stack.row { _1.check_box "all", tooltip: "Select all" }
          stack.text "Alice"
        end
      end
      assert_raises_with(Prawn::Errors::PdfUaViolation, /stack's header .* the field "all"/) do
        ua.call.stack(**options) do |outer|
          outer.stack(header: true) do |stack|
            stack.row { _1.check_box "all", tooltip: "Select all" }
            stack.text "Alice"
          end
        end
      end
    end

    # A family registered as "Helvetica" is that font, embedded: never the unembedded /Helv.
    helvetica = ua.call.tap { _1.register_font "Helvetica", normal: File.join(NativeBench::DATA_DIRECTORY, "fonts", "DejaVuSans.ttf") }
    helvetica.text_field "name", tooltip: "Name", value: "Zoë", font: "Helvetica"
    default_appearance = qpdf_objects(helvetica.to_s).values.filter_map { _1["value"] }.grep(Hash).find { _1["/T"] }.fetch("/DA").delete_prefix("u:")
    assert_match(%r{\A/F}, default_appearance)

    document = ua.call
    document.radio_button "size", value: "s", tooltip: "Size"
    assert_raises_with(ArgumentError, /already have a tooltip/) { document.radio_button "size", value: "m", tooltip: "Colour" }
  end

  def test_a_field_whose_value_cannot_be_drawn_leaves_neither_widget_nor_element_behind
    document = dejavu(Gamba.document(pdf: :ua, lang: "en", info: {Title: "Order"}))
    document.text "Order", role: :h1
    assert_raises(Prawn::Errors::IncompatibleStringEncoding) { document.prawn.text_field "name", at: [0, 600], width: 100, height: 20, value: "\u{10FFFD}", tooltip: "Name" }
    document.check_box "agree", tooltip: "I agree"
    pdf = document.to_s
    objects = PdfObjects.new(pdf)
    page = objects.value(objects.pages.first)

    assert_equal 1, page["/Annots"].size
    assert_equal 1, objects.of_type("/StructElem").count { _1["/S"] == "/Form" }
    assert_equal({"agree" => "I agree"}, tooltips(pdf))
    assert_valid_pdf_ua pdf
  end

  def test_a_deleted_page_takes_its_fields_form_elements_with_it
    document = dejavu(Gamba.document(pdf: :ua, lang: "en", info: {Title: "Order"}))
    document.text "Order", role: :h1
    document.check_box "agree", tooltip: "I agree"
    document.page_break
    document.check_box "news", tooltip: "Send me news"
    document.prawn.delete_page(-1)
    pdf = document.to_s

    assert_equal 1, PdfObjects.new(pdf).of_type("/StructElem").count { _1["/S"] == "/Form" }
    assert_valid_pdf_ua pdf
  end

  def test_a_tooltip_given_as_utf8_bytes_names_its_field_by_their_text
    document = dejavu(Gamba.document(pdf: :ua, lang: "fr", info: {Title: "Commande"}))
    document.text "Commande", role: :h1
    document.check_box "agree", tooltip: "J'accepte les conditions générales".b
    document.radio_button "size", value: "s", tooltip: "Taille préférée".b
    document.prawn.text_field "name", at: [0, 600], width: 200, height: 20, tooltip: "Prénom".b
    document.prawn.radio_buttons "colour", buttons: {"red" => [0, 560]}, tooltip: "Couleur préférée".b
    pdf = document.to_s

    assert_equal({"agree" => "J'accepte les conditions générales", "size" => "Taille préférée", "name" => "Prénom", "colour" => "Couleur préférée"}, tooltips(pdf))
    assert_valid_pdf_ua pdf
    assert_raises_with(ArgumentError, /tooltip is/) { Prawn::Document.new { text_field "name", at: [0, 700], width: 100, height: 20, tooltip: "Pr\xE9nom".b } }
    assert_raises_with(ArgumentError, /tooltip is/) { Prawn::Document.new { radio_buttons "size", buttons: {"s" => [0, 700]}, tooltip: "Taille pr\xE9f\xE9r\xE9e".b } }
    assert_raises_with(ArgumentError, /tooltip is/) { document.check_box "news", tooltip: "Nouveaut\xE9s".b }
  end

  def test_an_untagged_field_given_a_tooltip_gets_only_its_tu
    plain = Prawn::Document.new { text_field "name", at: [0, 700], width: 100, height: 20 }.render
    named = Prawn::Document.new { text_field "name", at: [0, 700], width: 100, height: 20, tooltip: "Your name" }.render

    assert_equal({"name" => "Your name"}, tooltips(named))
    refute_includes plain, "/TU"
    refute_includes plain, "/StructParent"
  end

  def test_choice_fields_store_the_export_value_and_draw_the_label
    [true, false].each do |list|
      source = Prawn::Document.new do
        field = choice_field "country", at: [40, 500], width: 120, height: 45, list:, options: ["France", "Belgium"]
        field.data[:Opt] = [["FR", "France"], ["BE", "Belgium"]].map { |pair| pair.map { PDF::Core::LiteralString.new(_1) } }
      end.render
      %w[Belgium BE].each do |choice|
        objects = PdfObjects.new(Gamba.fill(source, "country" => choice))
        widget = objects.value(objects.value(objects.pages.first)["/Annots"].first)

        assert_equal "u:BE", widget["/V"]
        assert_includes objects.stream(widget["/AP"]["/N"]), "(Belgium)"
      end
    end
  end

  def test_a_list_highlights_only_the_chosen_export_when_labels_match
    source = Prawn::Document.new do
      field = choice_field "city", at: [40, 500], width: 120, height: 45, list: true, options: ["Paris", "Paris"]
      field.data[:Opt] = %w[FR US].map { |code| [PDF::Core::LiteralString.new(code), PDF::Core::LiteralString.new("Paris")] }
    end.render
    objects = PdfObjects.new(Gamba.fill(source, "city" => "US"))
    widget = objects.value(objects.value(objects.pages.first)["/Annots"].first)
    drawing = objects.stream(widget["/AP"]["/N"])

    assert_equal "u:US", widget["/V"]
    assert_equal 1, drawing.scan(/ re f$/).size
    assert_operator drawing.index(" re f"), :>, drawing.index("(Paris)")
  end

  def test_fill_sets_values_and_draws_them_with_new_appearances
    filled = Gamba.fill(blank_form, "name" => "Alice Martin", "notes" => "Two lines\nof notes", "agree" => true, "size" => "m", "country" => "Belgique")
    fields = acro_form_fields(filled).to_h { [_1["fullname"], _1["value"]] }

    assert_equal({"name" => "u:Alice Martin", "notes" => "u:Two lines\nof notes", "agree" => "/Yes", "size" => "/m", "country" => "u:Belgique"}, fields)
    text = Open3.capture2("pdftotext", write(filled), "-").first
    ["Alice Martin", "of notes", "Belgique"].each { assert_includes text, _1 }
  end

  def test_flattening_preserves_a_page_object_named_flat0
    source = Prawn::Document.new do
      logo = ref!(Type: :XObject, Subtype: :Form, BBox: [0, 0, 40, 40], Resources: {})
      logo.stream = +"0 0 40 40 re f\n"
      state.page.xobjects[:Flat0] = logo
      add_content "q 1 0 0 1 10 10 cm /Flat0 Do Q"
      text_field "name", at: [100, 500], width: 120, height: 24
    end.render
    objects = PdfObjects.new(Gamba.fill(source, {"name" => "Alice"}, flatten: true))
    page = objects.value(objects.pages.first)
    forms = objects.value(objects.value(page["/Resources"])["/XObject"])

    assert_includes objects.stream(forms.fetch("/Flat0")), "0 0 40 40 re f"
    assert_includes objects.content(objects.pages.first), "/Flat0 Do"
    assert_equal 1, forms.values.count { objects.stream(_1).include?("(Alice)") }
  end

  def test_a_flattened_form_draws_its_values_into_the_page_and_keeps_no_field
    values = {"name" => "Alice Martin", "agree" => true, "size" => "m", "country" => "Belgique"}
    filled = Gamba.fill(blank_form, values)
    flat = Gamba.fill(blank_form, values, flatten: true)

    refute JSON.parse(Open3.capture2("qpdf", "--json=2", "--json-key=acroform", write(flat)).first).dig("acroform", "hasacroform")
    refute_includes Open3.capture2("qpdf", "--qdf", "--object-streams=disable", write(flat), "-").first.b, "/Widget"
    [Open3.capture2("mutool", "draw", "-q", "-F", "txt", "-o", "-", write(flat), "1").first, Open3.capture2("pdftotext", write(flat), "-").first].each do |text|
      ["Alice Martin", "Belgique"].each { assert_includes text, _1 }
    end
    assert_equal rasterized(filled), rasterized(flat)
  end

  # Tagged, the widget is also an object reference of a /Form element. A link or a bookmark hiding it keeps the widget
  # in the file, but not what its field held.
  def test_a_flattened_password_field_leaves_its_value_nowhere_in_the_file
    tagged = Prawn::Document.new do
      text_field "secret", at: [0, 550], width: 120, height: 20, password: true
      page = state.page.dictionary
      widget = page.data[:Annots].first
      root = ref!(Type: :StructTreeRoot)
      form = ref!(Type: :StructElem, S: :Form, P: root, Pg: page, K: [{Type: :OBJR, Obj: widget, Pg: page}])
      root.data.update(K: [form], ParentTree: ref!(Nums: [0, form]), ParentTreeNextKey: 1)
      widget.data[:StructParent] = 0
      @root.data.update(StructTreeRoot: root, MarkInfo: {Marked: true})
    end.render
    hiding = Prawn::Document.new do
      text_field "secret", at: [0, 550], width: 120, height: 20, password: true
      widget = state.page.dictionary.data[:Annots].first
      widget.data[:DV] = PDF::Core::LiteralString.new("hunter2")
      check_box "consent", at: [0, 500]
      choice_field "colour", at: [0, 450], width: 120, height: 50, options: %w[Red Green Blue], list: true
      consent, colour = state.page.dictionary.data[:Annots].last(2)
      consent.data[:F] = 2
      colour.data[:I] = [2]
      link_annotation([0, 0, 100, 100], A: {S: :Hide, T: [widget, consent, colour]})
      outlines = ref!(Type: :Outlines, Count: 1)
      item = ref!(Title: PDF::Core::LiteralString.new("Hide"), Parent: outlines, A: {S: :Hide, T: widget})
      outlines.data.update(First: item, Last: item)
      @root.data[:Outlines] = outlines
    end.render

    [[order_form, {}], [tagged, {}], [hiding, {"consent" => true}]].each do |form, values|
      flat = Gamba.fill(form, {"secret" => "swordfish", **values}, flatten: true)
      written = Open3.capture2("qpdf", "--qdf", "--object-streams=disable", "--preserve-unreferenced", write(flat), "-").first.b

      assert_includes written, "*********"
      ["swordfish", "hunter2", "/AS", "/I ["].each { refute_includes written, _1 }
      refute_includes written, "/Widget" if values.empty?
    end
  end

  # Of a flattened field's widgets, only one still on its page keeps its appearance, here one without a /Subtype that
  # viewers still show, masked; one on no page is not written at all.
  def test_a_flattened_field_leaves_its_appearance_only_where_it_shows
    form = Prawn::Document.new do
      text_field "secret", at: [0, 550], width: 120, height: 20, value: "hunter2", password: true
      page = state.page.dictionary
      widget = page.data[:Annots].last
      field = ref!(FT: :Tx, T: PDF::Core::LiteralString.new("secret"), Ff: widget.data[:Ff], DA: widget.data[:DA])
      shown = ref!(Type: :Annot, Rect: [0, 400, 120, 420], F: 4, P: page, Parent: field)
      nowhere = ref!(Type: :Annot, Subtype: :Widget, Rect: [0, 300, 120, 320], F: 4, Parent: field)
      field.data[:Kids] = [widget, shown, nowhere]
      widget.data.update(Parent: field).delete(:T)
      page.data[:Annots] << shown
      acro_form[:Fields].map! { _1.equal?(widget) ? field : _1 }
    end.render

    flat = Gamba.fill(form, {"secret" => "swordfish"}, flatten: true)
    written = Open3.capture2("qpdf", "--qdf", "--object-streams=disable", "--preserve-unreferenced", write(flat), "-").first.b
    objects = qpdf_objects(flat).values.map { _1["value"] }.grep(Hash)

    ["swordfish", "hunter2"].each { refute_includes written, _1 }
    assert objects.find { _1["/Rect"] == [0, 400, 120, 420] }.key?("/AP")
    assert_nil objects.find { _1["/Rect"] == [0, 300, 120, 320] }
  end

  # A /Form element holding only a flattened widget goes with it, its parent tree key too, and the next key stays past
  # those left. A widget not flattened, for want of a /Subtype, keeps its appearance.
  def test_flattening_leaves_no_empty_element_and_spares_what_it_did_not_draw
    tagged = Prawn::Document.new do
      text "alice"
      text_field "secret", at: [0, 550], width: 120, height: 20, password: true
      text_field "note", at: [0, 500], width: 120, height: 20, value: "bob note"
      page = state.page.dictionary
      widget, note = page.data[:Annots].last(2)
      note.data.delete(:Subtype)
      root = ref!(Type: :StructTreeRoot)
      form = ref!(Type: :StructElem, S: :Form, P: root, Pg: page, K: [{Type: :OBJR, Obj: widget, Pg: page}])
      sect = ref!(Type: :StructElem, S: :Sect, P: root, Pg: page, K: [form])
      paragraph = ref!(Type: :StructElem, S: :P, P: root, Pg: page, K: [0])
      root.data.update(K: [sect, paragraph], ParentTree: ref!(Nums: [0, form, 1, [paragraph]]), ParentTreeNextKey: 2)
      widget.data[:StructParent] = 0
      page.data[:StructParents] = 1
      @root.data.update(StructTreeRoot: root, MarkInfo: {Marked: true})
    end.render

    flat = Gamba.fill(tagged, {"secret" => "swordfish"}, flatten: true)
    objects = qpdf_objects(flat).values.map { _1["value"] }.grep(Hash)

    assert_empty objects.select { %w[/Form /Sect].include?(_1["/S"]) }
    assert_equal ["/P"], objects.filter_map { _1["/S"] if _1["/Type"] == "/StructElem" }
    tree = objects.find { _1["/Type"] == "/StructTreeRoot" }
    keys = objects.find { _1.key?("/Nums") }["/Nums"].each_slice(2).map(&:first)
    assert_operator tree["/ParentTreeNextKey"], :>, keys.max
    assert objects.find { _1["/T"] == "u:note" }.key?("/AP")
  end

  def test_fill_reads_the_size_of_a_default_appearance_in_linear_time
    sizes = {"/Helv 14 Tf 0 g" => "14.0", "/Helv 7.5 Tf" => "7.5", "/Helv 12. Tf" => "12.0", "/Helv 0 Tf 0 g" => "10.0", "/Helv Tf" => "10.0",
             "/Helv 1e9 Tf" => "10.0", "/Helv #{"9" * 100_000}x Tf" => "10.0", "/Helv #{"9" * 3000}x Tf" => "10.0",
             "/Helv 14 Tf% font\n0 g" => "14.0", "/Helv 14 Tf\0000 g" => "14.0", "/Helv 14 Tf[]0 d" => "14.0", "/Helv 12 Tf 0 g % 9 Tf" => "12.0"}
    sizes.each do |appearance, expected|
      form = Prawn::Document.new { text_field("name", at: [0, 700], width: 100, height: 20).data[:DA] = PDF::Core::LiteralString.new(appearance) }.render
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      filled = Gamba.fill(form, "name" => "Alice")

      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1, appearance[0, 20]
      assert_equal [expected], Open3.capture2("qpdf", "--qdf", "--object-streams=disable", write(filled), "-").first.b.scan(%r{^BT\n/Helv (\S+) Tf}).flatten, appearance[0, 20]
    end
  end

  def test_fill_drops_javascript_and_refuses_what_a_field_cannot_take
    form = Prawn::Document.new do
      widget = text_field "name", at: [0, 700], width: 100, height: 20
      widget.data[:AA] = {K: {S: :JavaScript, JS: PDF::Core::LiteralString.new("app.alert(1)")}}
      radio_buttons "size", buttons: {"s" => [0, 650]}
      choice_field "country", at: [0, 600], width: 100, height: 20, options: %w[France]
    end.render

    refute_includes Open3.capture2("qpdf", "--qdf", "--object-streams=disable", write(Gamba.fill(form, "name" => "Alice")), "-").first.b, "JavaScript"
    assert_raises(ArgumentError) { Gamba.fill(form, "surname" => "Martin") }
    assert_raises(ArgumentError) { Gamba.fill(form, "size" => "xl") }
    assert_raises(ArgumentError) { Gamba.fill(form, "country" => "Spain") }
    assert_raises(Prawn::Errors::IncompatibleStringEncoding) { Gamba.fill(form, "name" => "Ελένη") }
  end

  def test_fill_respects_the_maximum_number_of_characters
    [true, false].each do |comb|
      source = Prawn::Document.new { text_field "code", at: [20, 500], width: 120, height: 25, comb:, max_length: 4 }.render

      assert_raises(ArgumentError) { Gamba.fill(source, "code" => "ABCDE") }
      assert_raises(ArgumentError) { Gamba.fill(source, {"code" => "ABCDE"}, flatten: true) }
      assert_equal "u:ABCD", acro_form_fields(Gamba.fill(source, "code" => "ABCD")).first["value"]
    end
  end

  def test_fill_draws_a_comb_with_an_unusable_max_length_on_one_line
    [0, 2.5, PDF::Core::LiteralString.new("5")].each do |max_length|
      form = Prawn::Document.new { text_field("code", at: [0, 700], width: 100, height: 20, comb: true, max_length: 4).data[:MaxLen] = max_length }.render
      filled = Open3.capture2("qpdf", "--qdf", "--object-streams=disable", write(Gamba.fill(form, "code" => "AB")), "-").first.b

      refute_match(/\b(NaN|Inf)\b/, filled, max_length.inspect)
      assert_includes filled, "(AB) Tj", max_length.inspect
    end
  end

  # A control character PDFDocEncoding reads as an accent is written in UTF-16, so the name or option reads back as given.
  def test_a_field_named_with_a_control_character_is_filled_by_its_name
    form = Prawn::Document.new do
      text_field "a\u0018b", at: [0, 700], width: 100, height: 20
      choice_field "colour", at: [0, 650], width: 100, height: 20, options: ["x\u0019y", "Red"]
    end.render
    filled = Gamba.fill(form, "a\u0018b" => "alice", "colour" => "x\u0019y")

    assert_equal({"a\u0018b" => "u:alice", "colour" => "u:x\u0019y"}, acro_form_fields(filled).to_h { [_1["fullname"], _1["value"]] })
  end

  # Names in PDFDocEncoding read as they mean, and so do names whose UTF-8 does not decode; the bytes it leaves
  # undefined keep two names apart.
  def test_fill_reads_field_names_in_pdf_doc_encoding
    names = {"\x92 mark" => 700, "a\x7F" => 650, "a\xAD" => 600, "\xEF\xBB\xBFa\xE9" => 550, "\xEF\xBB\xBFa\xE8" => 500}
    form = Prawn::Document.new do
      names.each_with_index do |(name, y), index|
        widget = text_field "field#{index}", at: [0, y], width: 100, height: 20
        widget.data[:T] = PDF::Core::LiteralString.new(name.b)
      end
    end.render
    filled = Gamba.fill(form, "™ mark" => "alice", "a\u007F" => "bob", "a­" => "carol", "ï»¿aé" => "dave", "ï»¿aè" => "erin")

    assert_equal %w[u:alice u:bob u:carol u:dave u:erin], acro_form_fields(filled).map { _1["value"] }.sort
  end

  # A breve (0x18 in PDFDocEncoding) is not in Helvetica's Windows-1252: another option shows it as "?".
  def test_a_list_box_draws_an_option_helvetica_cannot_and_sets_another
    form = Prawn::Document.new do
      widget = choice_field "colour", at: [0, 700], width: 100, height: 40, options: %w[Red Blue], list: true
      widget.data[:Opt] = [PDF::Core::LiteralString.new("Red"), PDF::Core::LiteralString.new("x\x18y".b)]
    end.render
    filled = Gamba.fill(form, "colour" => "Red")

    assert_equal "u:Red", acro_form_fields(filled).first["value"]
  end

  # The option set is the one highlighted, not another that draws the same once its breve shows as "?".
  def test_a_list_box_highlights_only_the_option_set
    form = Prawn::Document.new do
      widget = choice_field "colour", at: [0, 700], width: 100, height: 40, options: %w[Red Blue], list: true
      widget.data[:Opt] = [PDF::Core::LiteralString.new("x?y"), PDF::Core::LiteralString.new("x\x18y".b)]
    end.render
    objects = PdfObjects.new(Gamba.fill(form, "colour" => "x?y"))
    widget = objects.value(objects.value(objects.pages.first)["/Annots"].first)

    assert_equal 1, objects.stream(widget["/AP"]["/N"]).scan(/ re f$/).size
  end

  def test_the_selected_index_distinguishes_labels_with_the_same_export
    source = Prawn::Document.new do
      field = choice_field "city", at: [40, 500], width: 120, height: 45, list: true, options: ["Paris", "Lyon"]
      field.data[:Opt] = %w[Paris Lyon].map { |city| [PDF::Core::LiteralString.new("FR"), PDF::Core::LiteralString.new(city)] }
      field.data[:V] = PDF::Core::LiteralString.new("FR")
    end.render
    objects = PdfObjects.new(Gamba.fill(source, "city" => "Lyon"))
    widget = objects.value(objects.value(objects.pages.first)["/Annots"].first)

    assert_equal "u:FR", widget["/V"]
    assert_equal [1], widget["/I"]
  end

  def test_a_filled_list_does_not_keep_the_previous_selection_index
    source = Prawn::Document.new do
      field = choice_field "country", at: [40, 500], width: 120, height: 45, list: true, options: ["France", "Belgium"], value: "France"
      field.data[:I] = [0]
    end.render
    objects = PdfObjects.new(Gamba.fill(source, "country" => "Belgium"))
    widget = objects.value(objects.value(objects.pages.first)["/Annots"].first)

    assert_equal "u:Belgium", widget["/V"]
    assert_equal [1], widget["/I"]
  end

  def test_combined_forms_keep_their_fields_renamed_where_two_share_a_name
    alice = Prawn::Document.new { text_field "name", at: [0, 700], width: 100, height: 20, value: "Alice" }.render
    bob = Prawn::Document.new do
      text_field "name", at: [0, 700], width: 100, height: 20, value: "Bob"
      start_new_page
      check_box "agree", at: [0, 700], checked: true
    end.render

    combined = Gamba.combine([alice, bob, {pdf: bob, pages: [1]}])
    fields = acro_form_fields(combined).to_h { [_1["fullname"], [_1["value"], _1["pageposfrom1"]]] }

    assert_equal({"name" => ["u:Alice", 1], "name_2" => ["u:Bob", 2], "agree" => ["/Yes", 3], "name_3" => ["u:Bob", 4]}, fields)
    assert_equal({"name" => "u:Alicia", "name_2" => "u:Bob"}, acro_form_fields(Gamba.fill(combined, "name" => "Alicia")).to_h { [_1["fullname"], _1["value"]] }.slice("name", "name_2"))
    assert_equal ["name"], acro_form_fields(Gamba.combine([{pdf: bob, pages: [1]}])).map { _1["fullname"] }
  end

  def test_native_fields_are_boxes_placed_by_the_layout
    pdf = native_order_form.to_s
    fields = acro_form_fields(pdf).to_h { [_1["fullname"], _1] }
    rectangles = qpdf_objects(pdf).values.filter_map { _1["value"] }.select { _1["/Subtype"] == "/Widget" }.map { [_1["/T"] || "u:size", _1["/Rect"]] }

    assert_equal %w[name notes agree size country colour], fields.keys
    assert_equal ["u:Alice Martin", "u:Two lines\nof notes", "/Yes", "/m", "u:Belgique", nil], fields.values.map { _1["value"] }
    assert_equal Gamba::Forms::MULTILINE, fields["notes"]["fieldflags"]
    # Beside an 80 pt label and a 6 pt gap, up to the right margin; a check box and radio buttons as wide as their size.
    assert_equal [[454, 20], [540, 38.5], [12, 12], [12, 12], [12, 12], [150, 20], [150, 38.5]], rectangles.map { |_, (left, bottom, right, top)| [(right - left).round(1), (top - bottom).round(1)] }
    assert_equal 36 + 80 + 6, rectangles.first.last.first
    assert_equal({"name" => "u:Bob", "size" => "/s"}, acro_form_fields(Gamba.fill(pdf, "name" => "Bob", "size" => "s")).to_h { [_1["fullname"], _1["value"]] }.slice("name", "size"))
  end

  def test_native_fields_draw_what_prawns_draw_at_the_same_place
    native = Gamba.document(margin: 36) do |document|
      document.text_field "name", value: "Alice Martin", width: 200
      document.check_box "agree", checked: true
      document.radio_button "size", value: "m", selected: true
    end
    prawn = Prawn::Document.new(margin: 36) do
      text_field "name", at: [0, 720], width: 200, height: 20, value: "Alice Martin"
      check_box "agree", at: [0, 700], checked: true
      radio_buttons "size", buttons: {"m" => [0, 688]}, selected: "m"
    end

    assert_equal rasterized(prawn.render), rasterized(native.to_s)
  end

  def test_a_native_field_that_does_not_fit_goes_to_the_next_page
    document = Gamba.document(margin: 36) do |yielded|
      yielded.stack(height: 710) { _1.text "Terms" }
      yielded.text_field "name"
      yielded.grid(columns: 2) do |grid|
        grid.check_box "agree"
        grid.check_box "news"
      end
    end
    fields = acro_form_fields(document.to_s).to_h { [_1["fullname"], _1["pageposfrom1"]] }

    assert_equal({"name" => 2, "agree" => 2, "news" => 2}, fields)
  end

  def test_native_fields_refuse_what_they_cannot_hold
    document = Gamba.document
    assert_raises(ArgumentError) { document.text_field "name", at: [0, 700] }
    assert_raises(ArgumentError) { document.text_field "code", comb: true }
    assert_raises(ArgumentError) { document.text_field "name", value: 42 }
    assert_raises(ArgumentError) { document.text_field "name", height: 0 }
    assert_raises(ArgumentError) { document.check_box "", checked: true }
    assert_raises(ArgumentError) { document.check_box "agree", size: -1 }
    assert_raises(ArgumentError) { document.radio_button "size", value: "" }
    assert_raises(ArgumentError) { document.choice_field "country", options: %w[France], value: "Spain" }
    assert_raises(ArgumentError) { document.text_field "name", role: :figure }
    assert_raises(ArgumentError) { document.radio_button "size", value: "Off" }
    assert_raises(ArgumentError) { document.check_box "agree", grow: 1 }
    assert_raises(ArgumentError) { document.check_box "agree", checked: "yes" }
    assert_raises(ArgumentError) { document.radio_button "size", value: "s", selected: 1 }
    assert_raises(ArgumentError) { document.text_field "code", comb: true, max_length: 0 }
    assert_raises(ArgumentError) { document.text_field "name", width: -50 }
    assert_raises(ArgumentError) { document.check_box "agree", width: 4 }
    %i[multiline password comb].each { |option| assert_raises(ArgumentError) { document.text_field "pin", :value => "1234", :max_length => 4, option => "no" } }
    assert_raises(ArgumentError) { document.choice_field "country", options: %w[France], list: 1 }
    %i[password multiline].each { |option| assert_raises(ArgumentError) { document.text_field "pin", :comb => true, :max_length => 4, option => true } }

    document.radio_button "size", value: "s", selected: true
    assert_raises(ArgumentError) { document.radio_button "size", value: "s" }
    assert_raises(ArgumentError) { document.radio_button "size", value: "m", selected: true }
  end

  def test_a_joining_widget_whose_appearance_raises_leaves_the_field_as_it_was
    prawn = Prawn::Document.new
    prawn.send(:joining_fields) do
      prawn.choice_field "country", at: [0, 700], width: 100, height: 12, options: %w[France Ελλάδα], list: true
      assert_raises(Prawn::Errors::IncompatibleStringEncoding) { prawn.choice_field "country", at: [0, 600], width: 100, height: 100, options: %w[France Ελλάδα], list: true }
    end
    pdf = prawn.render

    assert_equal 1, Open3.capture2("qpdf", "--qdf", "--object-streams=disable", write(pdf), "-").first.b.scan("/Widget").size
    assert_equal [["country", nil]], acro_form_fields(pdf).map { [_1["fullname"], _1["parent"]] }
  end

  def test_a_field_in_a_footer_is_one_field_with_a_widget_on_each_page
    document = Gamba.document do |yielded|
      yielded.footer do |stack, _page|
        stack.row(gap: 4) do |row|
          row.text_field "initials", width: 60
          row.radio_button "read", value: "yes"
        end
      end
      yielded.text "Terms"
      yielded.page_break
      yielded.text "Signature"
    end
    document.to_s
    pdf = document.to_s
    fields = acro_form_fields(pdf)

    assert_equal [["initials", 1], ["initials", 2], ["read", 1], ["read", 2]], fields.map { _1.values_at("fullname", "pageposfrom1") }.sort
    assert_equal 1, fields.select { _1["fullname"] == "initials" }.map { _1["parent"] }.compact.uniq.size
    assert_equal 4, qpdf_objects(pdf).values.count { _1.dig("value", "/Subtype") == "/Widget" }
    filled = Gamba.fill(pdf, "initials" => "AM", "read" => "yes")
    assert_equal 2, Open3.capture2("pdftotext", write(filled), "-").first.scan("AM").size
    assert_equal ["/yes"] * 2, acro_form_fields(filled).select { _1["fullname"] == "read" }.map { _1["value"] }
  end

  def test_prawns_radio_buttons_first_keep_their_place_in_the_file
    pdf = Prawn::Document.new do
      radio_buttons "size", buttons: {"s" => [0, 700], "m" => [20, 700]}, selected: "m"
      text_field "name", at: [0, 600], width: 100, height: 20
    end.render
    objects = qpdf_objects(pdf).filter_map { |key, object| [key[/\d+/].to_i, object["value"]] if object["value"].is_a?(Hash) }
    acro_form = objects.find { _2.key?("/Fields") }.first

    assert(objects.select { _2["/Subtype"] == "/Widget" && _2.key?("/Parent") }.all? { _1.first < acro_form })
  end

  def test_a_repeated_field_keeps_its_size_and_its_buttons_agree_with_its_value
    document = Gamba.document do |yielded|
      yielded.footer do |stack, page|
        stack.row(gap: 4) do |row|
          row.text_field "initials", width: 80, size: 16
          row.radio_button "read", value: "yes", selected: page.number == 2
        end
      end
      yielded.text "Terms"
      yielded.page_break
      yielded.prawn.radio_buttons "size", buttons: {"m" => [0, 600]}
      yielded.prawn.start_new_page
      yielded.radio_button "size", value: "m", selected: true
    end
    pdf = document.to_s
    widgets = qpdf_objects(pdf).values.filter_map { _1["value"] }.select { _1["/Subtype"] == "/Widget" && _1.key?("/AS") }

    assert_equal ["/m"] * 2 + ["/yes"] * 3, widgets.map { _1["/AS"] }.sort
    filled = Open3.capture2("qpdf", "--qdf", "--object-streams=disable", write(Gamba.fill(pdf, "initials" => "AM")), "-").first.b
    assert_equal 6, filled.scan("/Helv 16.0 Tf").size # each widget's default appearance and its appearance stream
    refute_includes filled, "/Helv 10.0 Tf"
  end

  def test_native_fields_join_a_field_of_their_name_and_kind
    document = Gamba.document
    document.prawn.radio_buttons "size", buttons: {"s" => [0, 700]}
    document.radio_button "size", value: "m", selected: true
    document.text_field "name", value: "Alice"
    document.text_field "name", value: "Alice"

    fields = acro_form_fields(document.to_s)
    assert_equal [["name", "u:Alice"], ["name", "u:Alice"], ["size", "/m"], ["size", "/m"]], fields.map { _1.values_at("fullname", "value") }.sort
    assert_raises(ArgumentError) { document.check_box "name" }
    assert_raises(ArgumentError) { document.text_field "name", value: "Bob" }
    assert_raises(ArgumentError) { document.radio_button "name", value: "a" }
    assert_raises(ArgumentError) { document.text_field "size" }
    assert_raises(ArgumentError) { document.text_field "name", value: "Alice", size: 20 }
  end

  def test_native_fields_join_a_password_field_only_with_the_same_value
    document = Gamba.document
    document.text_field "pin", value: "1234", password: true
    document.text_field "pin", value: "1234", password: true

    assert_raises(ArgumentError) { document.text_field "pin", value: "987654", password: true }
  end

  def test_a_native_radio_button_joins_prawns_group_named_by_a_symbol
    document = Gamba.document
    document.prawn.radio_buttons :size, buttons: {"s" => [0, 700]}
    document.radio_button "size", value: "m", selected: true

    assert_equal [["size", "/m"]] * 2, acro_form_fields(document.to_s).map { _1.values_at("fullname", "value") }
    assert_equal 1, qpdf_objects(document.to_s).values.count { _1.dig("value", "/FT") == "/Btn" }
  end

  def test_a_native_field_joins_only_the_field_its_name_was_first_given
    document = Gamba.document
    document.prawn.radio_buttons "name", buttons: {"a" => [0, 700]}
    document.prawn.text_field "name", at: [0, 650], width: 100, height: 20

    assert_raises(ArgumentError) { document.text_field "name" }
  end

  def test_a_square_field_in_a_narrower_box_cannot_fit
    assert_raises(Prawn::Errors::CannotFit) { Gamba.document.grid(columns: 60) { |grid| 60.times { grid.check_box "agree#{_1}" } } }
  end

  def test_a_decorated_stack_of_fields_is_decorated_on_each_page
    document = Gamba.document do |yielded|
      yielded.stack(border_width: 1, padding: 4, gap: 4) { |stack| 40.times { stack.text_field "field#{_1}" } }
    end
    pages = Open3.capture2("qpdf", "--qdf", "--object-streams=disable", write(document.to_s), "-").first.b.scan(/^%% Contents for page \d+\n.*?endstream/m)

    assert_equal [true] * 2, pages.map { _1.include?(" re") }
  end

  def test_fill_never_stores_a_password
    form = Prawn::Document.new { text_field "pin", at: [0, 700], width: 100, height: 20, password: true }.render
    # Not digits, which the file's random /ID may hold.
    filled = Gamba.fill(form, "pin" => "sesame")

    assert_nil acro_form_fields(filled).first["value"]
    refute_includes Open3.capture2("qpdf", "--qdf", "--object-streams=disable", write(filled), "-").first.b, "sesame"
  end

  def test_a_native_field_left_no_width_in_its_row_cannot_fit
    document = Gamba.document

    assert_raises(Prawn::Errors::CannotFit) do
      document.row do |row|
        row.text "Name", width: document.prawn.bounds.width
        row.text_field "name", value: "Alice"
      end
    end
  end

  # Names are compared as they read, whatever their encoding, so that both fields can still be filled.
  def test_combined_fields_named_alike_in_other_encodings_are_renamed
    forms = ["Pr\xE9nom", "\xEF\xBB\xBFPr\xC3\xA9nom", "\xFE\xFF\x00P\x00r\x00\xE9\x00n\x00o\x00m"].map do |name|
      Prawn::Document.new do
        widget = text_field "name", at: [0, 700], width: 100, height: 20
        widget.data[:T] = PDF::Core::LiteralString.new(name.b)
      end.render
    end
    filled = Gamba.fill(Gamba.combine(forms), "Prénom" => "alice", "Prénom_2" => "bob", "Prénom_3" => "carol")

    assert_equal({"Prénom" => "u:alice", "Prénom_2" => "u:bob", "Prénom_3" => "u:carol"}, acro_form_fields(filled).to_h { [_1["fullname"], _1["value"]] })
  end

  # A control character PDFDocEncoding reads as an accent stays one in the new name.
  def test_combined_fields_named_with_a_control_character_are_renamed_as_they_read
    forms = Array.new(2) do
      Prawn::Document.new do
        widget = text_field "name", at: [0, 700], width: 100, height: 20
        widget.data[:T] = PDF::Core::LiteralString.new("\xFE\xFF\x00a\x00\x18".b)
      end.render
    end
    filled = Gamba.fill(Gamba.combine(forms), "a\u0018" => "alice", "a\u0018_2" => "bob")

    assert_equal({"a\u0018" => "u:alice", "a\u0018_2" => "u:bob"}, acro_form_fields(filled).to_h { [_1["fullname"], _1["value"]] })
  end

  # Fill renames as it copies: the new name must read back the same before the file is written.
  def test_filling_a_form_whose_fields_share_a_name_beyond_ascii
    form = Prawn::Document.new do
      2.times do |index|
        widget = text_field "name#{index}", at: [0, 700 - (30 * index)], width: 100, height: 20
        widget.data[:T] = PDF::Core::LiteralString.new("Pr\xE9nom".b)
      end
    end.render
    filled = Gamba.fill(form, "Prénom" => "alice", "Prénom_2" => "bob")

    assert_equal({"Prénom" => "u:alice", "Prénom_2" => "u:bob"}, acro_form_fields(filled).to_h { [_1["fullname"], _1["value"]] })
  end

  private

  def tagged_form
    document = Gamba.document(pdf: :ua, lang: "en", info: {Title: "Order"})
    dejavu(document)
    document.text "Order", role: :h1
    document.row(gap: 6) do |row|
      row.text "Name", width: 80
      row.text_field "name", tooltip: "Your name"
    end
    document.row(gap: 4) do |row|
      row.check_box "agree", tooltip: "I agree to the terms"
      row.text "I agree to the terms"
    end
    document.row(gap: 4) do |row|
      row.radio_button "size", value: "s", tooltip: "Size"
      row.radio_button "size", value: "m", selected: true
    end
    document.choice_field "country", options: %w[France Belgique], tooltip: "Country"
    document
  end

  def dejavu(document)
    skip CORPUS_MISSING_MESSAGE unless File.directory?(NativeBench::DATA_DIRECTORY)
    fonts = File.join(NativeBench::DATA_DIRECTORY, "fonts")
    document.register_font "DejaVu", normal: File.join(fonts, "DejaVuSans.ttf")
    document.style :default, font: "DejaVu"
    document.prawn.font("DejaVu")
    document
  end

  def assert_valid_pdf_ua(pdf)
    require_verapdf

    assert_nil Gamba::PdfCheck.pdf_a_failure(pdf, flavour: "ua1")
  end

  def assert_raises_with(error, message, &)
    raised = assert_raises(error, &)
    assert_match message, raised.message
  end

  def native_order_form
    Gamba.document(margin: 36) do |document|
      document.row(gap: 6) do |row|
        row.text "Name", width: 80
        row.text_field "name", value: "Alice Martin"
      end
      document.text_field "notes", value: "Two lines\nof notes", multiline: true
      document.row(gap: 4) do |row|
        row.check_box "agree", checked: true
        row.text "I agree to the terms"
      end
      document.row(gap: 4) do |row|
        %w[s m].each do |size|
          row.radio_button "size", value: size, selected: size == "m"
          row.text size.upcase, width: 20
        end
      end
      document.stack(gap: 4) do |stack|
        stack.choice_field "country", options: %w[France Belgique], value: "Belgique", width: 150
        stack.choice_field "colour", options: %w[Red Green Blue], list: true, width: 150
      end
    end
  end

  def order_form
    Prawn::Document.new do
      text "Order form"
      text_field "name", at: [0, 680], width: 200, height: 20, value: "Alice Martin"
      text_field "notes", at: [0, 650], width: 200, height: 60, value: "First line, a sentence long enough to wrap\nSecond", multiline: true
      text_field "code", at: [0, 580], width: 120, height: 20, value: "75001", comb: true, max_length: 6
      text_field "secret", at: [0, 550], width: 120, height: 20, value: "hunter2", password: true
      check_box "agree", at: [0, 520], checked: true
      check_box "news", at: [20, 520]
      radio_buttons "size", buttons: {"s" => [0, 500], "m" => [20, 500], "l" => [40, 500]}, selected: "m"
      choice_field "country", at: [0, 470], width: 120, height: 20, options: %w[France Belgique Suisse], value: "Belgique"
      choice_field "colour", at: [150, 470], width: 120, height: 50, options: %w[Red Green Blue], value: "Green", list: true
      text_field "Prénom", at: [0, 400], width: 120, height: 20, value: "Zoë"
    end.render
  end

  def blank_form
    Prawn::Document.new do
      text "Order form"
      text_field "name", at: [0, 680], width: 200, height: 20
      text_field "notes", at: [0, 650], width: 200, height: 60, multiline: true
      check_box "agree", at: [0, 560]
      radio_buttons "size", buttons: {"s" => [0, 530], "m" => [20, 530]}
      choice_field "country", at: [0, 500], width: 120, height: 20, options: %w[France Belgique]
    end.render
  end

  def rasterized(pdf)
    Dir.mktmpdir do |directory|
      Oracle.rasterize(write(pdf), File.join(directory, "page")).map { File.binread(_1) }
    end
  end

  def write(pdf)
    path = File.join(Dir.mktmpdir, "form.pdf")
    File.binwrite(path, pdf)
    path
  end

  def acro_form_fields(pdf)
    JSON.parse(Open3.capture2("qpdf", "--json=2", "--json-key=acroform", write(pdf)).first).fetch("acroform").fetch("fields")
  end

  # Each field's tooltip by its name: a radio group's on the group, the parent of its buttons.
  def tooltips(pdf)
    qpdf_objects(pdf).values.filter_map { _1["value"] }.grep(Hash).select { _1.key?("/TU") }.to_h { [_1["/T"].delete_prefix("u:"), _1["/TU"].delete_prefix("u:")] }
  end

  def qpdf_objects(pdf)
    JSON.parse(Open3.capture2("qpdf", "--json=2", "--json-key=qpdf", write(pdf)).first).fetch("qpdf").last
  end
end
