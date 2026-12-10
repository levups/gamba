# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "open3"
require "gamba/prawn"
require_relative "support/pdf_objects"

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
    assert_raises(ArgumentError) { document.text_field "", at: [0, 700], width: 100, height: 20 }
    assert_raises(ArgumentError) { document.radio_buttons "size", buttons: {"s" => [0, 0]}, selected: "xl" }
    assert_raises(ArgumentError) { document.choice_field "country", at: [0, 700], width: 100, height: 20, options: %w[France], value: "Spain" }
    assert_raises(Prawn::Errors::PdfAViolation) { Prawn::Document.new(pdf_a: true).check_box "agree", at: [0, 700] }
    assert_raises(Prawn::Errors::PdfUaViolation) { Gamba.document(pdf: :ua, lang: "en", info: {Title: "Order"}).prawn.check_box "agree", at: [0, 700] }
  end

  def test_fill_sets_values_and_draws_them_with_new_appearances
    filled = Gamba.fill(blank_form, "name" => "Alice Martin", "notes" => "Two lines\nof notes", "agree" => true, "size" => "m", "country" => "Belgique")
    fields = acro_form_fields(filled).to_h { [_1["fullname"], _1["value"]] }

    assert_equal({"name" => "u:Alice Martin", "notes" => "u:Two lines\nof notes", "agree" => "/Yes", "size" => "/m", "country" => "u:Belgique"}, fields)
    text = Open3.capture2("pdftotext", write(filled), "-").first
    ["Alice Martin", "of notes", "Belgique"].each { assert_includes text, _1 }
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

  def qpdf_objects(pdf)
    JSON.parse(Open3.capture2("qpdf", "--json=2", "--json-key=qpdf", write(pdf)).first).fetch("qpdf").last
  end
end
