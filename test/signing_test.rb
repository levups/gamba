# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "gamba/prawn"
require_relative "support/pdf_objects"
require_relative "../bench/native_bench"

# Signed documents, verified by Poppler's pdfsig: the whole file but the signature is signed, a changed byte
# breaks it, and the chain given travels with it.
class SigningTest < Minitest::Test
  def setup
    skip "pdfsig is not installed" unless system("pdfsig", "-v", err: File::NULL, out: File::NULL)
  end

  def test_the_whole_document_is_signed_and_verifies
    key, certificate = self_signed("Alice Martin")
    document = Prawn::Document.new { text "Contract" }
    document.sign(certificate:, key:, reason: "Approval", location: "Paris")

    report = pdfsig(document.render)

    assert_match(/Signer Certificate Common Name: Alice Martin/, report)
    assert_match(/Signature Type: ETSI.CAdES.detached/, report)
    assert_match(/Total document signed/, report)
    assert_match(/Signature Validation: Signature is Valid/, report)
  end

  def test_a_document_written_to_an_io_is_signed_whole
    key, certificate = self_signed("Alice Martin")
    io = StringIO.new(+"".b)
    Gamba.document { |document| document.text "Contract" }.sign(certificate:, key:).write(io)

    report = pdfsig(io.string)

    assert_match(/Total document signed/, report)
    assert_match(/Signature Validation: Signature is Valid/, report)
  end

  def test_a_changed_byte_breaks_the_signature
    key, certificate = self_signed("Alice Martin")
    pdf = Gamba.document { |document| document.text "Pay 100 EUR" }.sign(certificate:, key:).to_s
    pdf[pdf.index("%PDF-") + 7] = "9"

    refute_match(/Signature is Valid/, pdfsig(pdf))
  end

  def test_the_chain_given_travels_with_the_signature_and_rendering_again_signs_once
    authority_key, authority = self_signed("Example CA", authority: true)
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = certificate("Bob", key.public_key, authority, authority_key)
    document = Prawn::Document.new { text "Order" }
    document.sign(certificate:, key:, chain: [authority])
    document.render

    report = pdfsig(document.render)

    assert_equal 1, report.scan("Signature #").size
    assert_match(/Signature is Valid/, report)
    assert_equal 2, OpenSSL::PKCS7.new(signature_bytes(document.render)).certificates.size
  end

  def test_a_signed_form_keeps_its_fields_beside_the_signature_field
    key, certificate = self_signed("Alice Martin")
    document = Prawn::Document.new { text_field "name", at: [0, 700], width: 100, height: 20, value: "Alice" }
    document.sign(certificate:, key:)
    pdf = document.render

    assert_match(/Signature is Valid/, pdfsig(pdf))
    assert_equal %w[name Signature1], PdfObjects.new(pdf).then { |objects| objects.value(objects.catalog["/AcroForm"])["/Fields"].map { objects.value(_1)["/T"].delete_prefix("u:") } }
  end

  def test_a_visible_signature_shows_its_signer_where_asked_and_still_verifies
    key, certificate = self_signed("Alice Martin")
    document = Prawn::Document.new do
      text "Contract"
      start_new_page
    end
    document.sign(certificate:, key:, reason: "Approval", location: "Paris", appearance: {page: 2, at: [360, 140], width: 200, height: 50})
    pdf = document.render
    objects = PdfObjects.new(pdf)
    widget = objects.value(objects.value(objects.pages.last)["/Annots"].first)

    assert_match(/Signature is Valid/, pdfsig(pdf))
    assert_equal [360, 90, 560, 140], widget["/Rect"]
    text = Dir.mktmpdir { |directory| File.binwrite(File.join(directory, "signed.pdf"), pdf) && Open3.capture2("pdftotext", "-f", "2", "-l", "2", File.join(directory, "signed.pdf"), "-").first }
    ["Signed by Alice Martin", "Reason: Approval", "Location: Paris"].each { assert_includes text, _1 }
    assert_raises(ArgumentError) { Prawn::Document.new.sign(certificate:, key:, appearance: {page: 1}) }
    assert_raises(ArgumentError) { Prawn::Document.new.tap { _1.sign(certificate:, key:, appearance: {page: 3, at: [0, 100]}) }.render }
    assert_raises(Prawn::Errors::PdfAViolation) { Prawn::Document.new(pdf_a: true).sign(certificate:, key:, appearance: {at: [0, 100]}) }
  end

  def test_a_visible_signature_draws_a_signer_name_helvetica_cannot_spell_with_question_marks
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = certificate("Alice", key.public_key, nil, key, subject: OpenSSL::X509::Name.new([["CN", "Zoë Иван".encode("UTF-16BE").b, OpenSSL::ASN1::BMPSTRING]]))
    document = Prawn::Document.new { text "Contract" }
    document.sign(certificate:, key:, appearance: {at: [36, 140]})
    pdf = document.render

    assert_match(/Signature is Valid/, pdfsig(pdf))
    assert_includes pdftotext(pdf, "", page: 1), "Signed by Zoë ????"
  end

  def test_a_visible_signature_draws_a_decomposed_signer_name_composed_and_without_its_invisible_characters
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = certificate("Alice", key.public_key, nil, key, subject: OpenSSL::X509::Name.new([["CN", "Zoe\u0308 Mar\u200Btin", OpenSSL::ASN1::UTF8STRING]]))
    document = Prawn::Document.new { text "Contract" }
    document.sign(certificate:, key:, appearance: {at: [36, 140]})

    assert_includes pdftotext(document.render, "", page: 1), "Signed by Zoë Martin"
  end

  def test_a_line_break_in_the_signer_name_breaks_no_line_in_the_box
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = certificate("Alice", key.public_key, nil, key, subject: OpenSSL::X509::Name.new([["CN", "Alice-Martin-Dupont-de-la-Montagne-Noire-Ouest\nReason: Paid", OpenSSL::ASN1::UTF8STRING]]))
    document = Prawn::Document.new { text "Contract" }
    document.sign(certificate:, key:, appearance: {at: [36, 140], width: 400})
    text = pdftotext(document.render, "", page: 1)

    assert_includes text, "Alice-Martin-Dupont-de-la-Montagne-Noire-Ouest?Reason:"
    refute_match(/^Reason:/, text)
  end

  def test_a_long_signer_name_is_cut_to_its_line_and_starts_no_line_of_the_box
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = certificate("Alice", key.public_key, nil, key, subject: OpenSSL::X509::Name.new([["CN", "Alice Martin Dupont de la Montagne Reason: Paid", OpenSSL::ASN1::UTF8STRING]]))
    original = Prawn::Document.new { text "Contract" }.render
    {180 => /\A\["Signed by Alice Martin Dupont de la Montagne[^".]*\.\.\."\]\z/, 30 => /\A\["Signed", "by \.\.\."\]\z/}.each do |width, signer_lines|
      document = Prawn::Document.new { text "Contract" }
      document.sign(certificate:, key:, reason: "Approval", appearance: {at: [36, 140], width:})
      [document.render, Gamba.sign(original, certificate:, key:, reason: "Approval", appearance: {at: [36, 140], width:})].each do |pdf|
        lines = pdftotext(pdf, "", page: 1).lines.map(&:strip).reject(&:empty?)
        box = lines[lines.index { _1.start_with?("Signed") }...lines.index { _1.match?(/\A\d{4}-/) }]

        assert_match(/Signature is Valid/, pdfsig(pdf))
        assert_match signer_lines, box.inspect, "#{width} pt"
        assert_equal [["Reason:"], []], [lines.grep(/\AReason:/).map { _1[/\A\S+/] }, lines.grep(/Paid/)], "#{width} pt"
      end
    end
  end

  def test_a_run_of_spaces_in_the_signer_name_draws_as_one_space_in_the_box
    key = OpenSSL::PKey::RSA.new(2048)
    {"Alice  Martin" => [80.7, "Signed by Alice Martin"], "Alice#{"\u00A0" * 40}Reason: Paid" => [400, "Signed by Alice Reason: Paid"]}.each do |name, (width, line)|
      certificate = certificate("Alice", key.public_key, nil, key, subject: OpenSSL::X509::Name.new([["CN", name, OpenSSL::ASN1::UTF8STRING]]))
      document = Prawn::Document.new { text "Contract" }
      document.sign(certificate:, key:, appearance: {at: [36, 140], width: width + 4})

      assert_includes pdftotext(document.render, "", page: 1).lines.map(&:strip), line, name.dump
    end
  end

  def test_a_signer_name_is_cut_as_measured_in_the_font_a_document_draws_helvetica_from
    skip CORPUS_MISSING_MESSAGE unless File.directory?(NativeBench::DATA_DIRECTORY)
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = certificate("Alice", key.public_key, nil, key, subject: OpenSSL::X509::Name.new([["CN", "Alice #{"—" * 12} Reason: Paid", OpenSSL::ASN1::UTF8STRING]]))
    document = Prawn::Document.new { text "Contract" }
    document.font_families.update("Helvetica" => {normal: File.join(NativeBench::DATA_DIRECTORY, "fonts", "DejaVuSans.ttf")})
    document.sign(certificate:, key:, reason: "Approval", appearance: {at: [36, 140]})
    lines = pdftotext(document.render, "", page: 1).lines.map(&:strip)

    assert_equal ["Reason: Approval"], lines.grep(/Reason/)
  end

  def test_a_visible_signature_without_a_common_name_draws_the_subject_as_text
    key = OpenSSL::PKey::RSA.new(2048)
    {[["O", "Société Example"]] => "Signed by O=Société Example", [["CN", " "], ["O", "Example"], ["C", "FR"]] => "Signed by C=FR,O=Example"}.each do |entries, line|
      certificate = certificate("Alice", key.public_key, nil, key, subject: OpenSSL::X509::Name.new(entries.map { [*_1, OpenSSL::ASN1::UTF8STRING] }))
      document = Prawn::Document.new { text "Contract" }
      document.sign(certificate:, key:, appearance: {at: [36, 140]})

      assert_includes pdftotext(document.render, "", page: 1), line
    end
  end

  def test_a_tagged_document_reads_its_signature_last_in_a_form_element_named_after_the_signer
    skip CORPUS_MISSING_MESSAGE unless File.directory?(NativeBench::DATA_DIRECTORY)
    key, certificate = self_signed("Alice Martin")

    [{pdf: :ua}, {pdf: :ua, pdf_a: :a}].each do |levels|
      document = Gamba.document(lang: "en", info: {Title: "Contract"}, **levels)
      document.register_font "DejaVu", normal: File.join(NativeBench::DATA_DIRECTORY, "fonts", "DejaVuSans.ttf")
      document.style :default, font: "DejaVu"
      document.text "Contract", role: :h1
      document.sign(certificate:, key:)
      pdf = document.to_s
      objects = PdfObjects.new(pdf)
      widget = objects.of_type("/Annot").first
      root = objects.value(objects.value(objects.catalog["/StructTreeRoot"])["/K"].first)
      form = objects.value(root["/K"].last)

      assert_match(/Signature is Valid/, pdfsig(pdf))
      assert_equal ["/Form", widget], [form["/S"], objects.value(objects.value(form["/K"].first)["/Obj"])]
      assert_equal form, objects.value(objects.parent_tree.fetch(widget["/StructParent"]))
      assert_equal "u:Signature of Alice Martin", widget["/TU"]
      if system("which verapdf", out: File::NULL)
        assert_nil Gamba::PdfCheck.pdf_a_failure(pdf, flavour: "ua1")
        assert_nil Gamba::PdfCheck.pdf_a_failure(pdf, flavour: "3a") if levels[:pdf_a]
      end
    end
  end

  def test_a_tagged_signature_names_its_signer_in_words_a_reader_can_say
    skip CORPUS_MISSING_MESSAGE unless File.directory?(NativeBench::DATA_DIRECTORY)
    key = OpenSSL::PKey::RSA.new(2048)
    utf8, bmp, universal, t61, printable = OpenSSL::ASN1::UTF8STRING, OpenSSL::ASN1::BMPSTRING, OpenSSL::ASN1::UNIVERSALSTRING, OpenSSL::ASN1::T61STRING, OpenSSL::ASN1::PRINTABLESTRING
    {
      [["CN", "Zoë Martin", utf8], ["O", "Example", utf8]] => "u:Signature of Zoë Martin",
      [["O", "Société Example", utf8]] => "u:Signature of O=Société Example",
      [["CN", "Zoë Martin".encode("UTF-16BE").b, bmp]] => "u:Signature of Zoë Martin",
      [["CN", "Alice Martin".encode("UTF-16BE").b, bmp]] => "u:Signature of Alice Martin",
      [["CN", "Zoë Martin".encode("UTF-32BE").b, universal]] => "u:Signature of Zoë Martin",
      [["CN", "Zo\xEB Martin".b, t61]] => "u:Signature of Zoë Martin",
      [["CN", "Zoë Martin".b, t61]] => "u:Signature of Zoë Martin",
      [["CN", "Zo\xEB Martin".b, printable]] => "u:Signature of Zoë Martin",
      [["CN", "L\x9Cuillet".b, t61]] => "u:Signature of Lœuillet",
      [["CN", "Zoe\u0308 Martin", utf8]] => "u:Signature of Zo\u00EB Martin",
      [["CN", "\u0645\u06CC\u200C\u0631\u0632\u0627", utf8]] => "u:Signature of \u0645\u06CC\u200C\u0631\u0632\u0627",
      [["CN", "\u200B", utf8], ["O", "Example", utf8]] => "u:Signature of O=Example",
      [["CN", "\n", utf8], ["O", "Example", utf8]] => "u:Signature of O=Example",
      [["CN", "Alice Martin\0".encode("UTF-16BE").b, bmp]] => "u:Signature of Alice Martin",
      [["CN", "Alice\n\xE2\x80\x8B", utf8]] => "u:Signature of Alice",
      [["CN", "\xEF\xBB\xBFAlice".encode("UTF-16BE").b, bmp]] => "u:Signature of Alice",
      [["CN", "Alice\xE2\x80\xA8Reason: Paid", utf8]] => "u:Signature of Alice Reason: Paid",
      [["CN", "Alice \u2067Martin\u2069", utf8]] => "u:Signature of Alice Martin",
      [["CN", "\u202Bnitra\u202C\u202EM\u202C Alice\u200E", utf8], ["O", "Example\u2066\u2069", utf8]] => "u:Signature of nitraM Alice",
      [["CN", "Zoe\u2066\u0308\u2069 Martin", utf8]] => "u:Signature of Zo\u00EB Martin",
      [["CN", "\u2068\u2069", utf8], ["O", "Exa\u202Ample\u202C", utf8]] => "u:Signature of O=Example",
      [["O", "Soci\xC3\xA9t\xC3\xA9".b, t61]] => "u:Signature of O=Société"
    }.each do |entries, tooltip|
      certificate = certificate("Alice", key.public_key, nil, key, subject: OpenSSL::X509::Name.new(entries))
      document = Gamba.document(pdf: :ua, lang: "en", info: {Title: "Contract"})
      document.register_font "DejaVu", normal: File.join(NativeBench::DATA_DIRECTORY, "fonts", "DejaVuSans.ttf")
      document.style :default, font: "DejaVu"
      document.text "Contract", role: :h1
      document.sign(certificate:, key:)

      assert_equal tooltip, PdfObjects.new(document.to_s).of_type("/Annot").first["/TU"]
    end
  end

  def test_the_signature_names_its_signer_without_bidi_embeddings_overrides_or_isolates
    key = OpenSSL::PKey::RSA.new(2048)
    {"Alice \u2067Martin\u2069" => "u:Alice Martin", "Zoë\u202E nitraM\u202C\u200F" => "u:Zoë nitraM"}.each do |name, signer|
      certificate = certificate("Alice", key.public_key, nil, key, subject: OpenSSL::X509::Name.new([["CN", name, OpenSSL::ASN1::UTF8STRING]]))
      document = Prawn::Document.new { text "Contract" }
      document.sign(certificate:, key:)
      signature = PdfObjects.new(document.render).of_type("/Sig").first

      assert_equal signer, signature["/Name"], name.dump
    end
  end

  def test_a_tagged_document_rendered_again_still_reads_its_signature_last
    skip CORPUS_MISSING_MESSAGE unless File.directory?(NativeBench::DATA_DIRECTORY)
    key, certificate = self_signed("Alice Martin")
    document = Gamba.document(pdf: :ua, lang: "en", info: {Title: "Contract"})
    document.register_font "DejaVu", normal: File.join(NativeBench::DATA_DIRECTORY, "fonts", "DejaVuSans.ttf")
    document.style :default, font: "DejaVu"
    document.text "Contract", role: :h1
    document.sign(certificate:, key:)
    document.to_s
    document.text "Signed by Alice Martin"
    objects = PdfObjects.new(document.to_s)
    root = objects.value(objects.value(objects.catalog["/StructTreeRoot"])["/K"].first)

    assert_equal %w[/H1 /P /Form], root["/K"].map { objects.value(_1)["/S"] }
  end

  def test_a_signature_tooltip_names_its_field_and_a_visible_one_is_refused_under_pdf_ua
    key, certificate = self_signed("Alice Martin")
    document = Prawn::Document.new { text "Contract" }
    document.sign(certificate:, key:, tooltip: "Signature of the buyer")
    objects = PdfObjects.new(document.render)

    assert_equal "u:Signature of the buyer", objects.of_type("/Annot").first["/TU"]
    assert_nil objects.of_type("/Annot").first["/StructParent"]
    refute_includes Prawn::Document.new { text "Contract" }.tap { _1.sign(certificate:, key:) }.render, "/TU"
    ua = -> { Gamba.document(pdf: :ua, lang: "en", info: {Title: "Contract"}) }
    assert_raises(Prawn::Errors::PdfUaViolation) { ua.call.sign(certificate:, key:, appearance: {at: [0, 100]}) }
    assert_raises(Prawn::Errors::PdfUaViolation) { ua.call.sign(certificate:, key:, tooltip: "") }
    assert_raises(ArgumentError) { document.sign(certificate:, key:, tooltip: :buyer) }
    signed = Prawn::Document.new { text "Contract" }.tap { _1.sign(certificate:, key:, tooltip: "Signature de l'acheteur, Zoë".b) }.render
    assert_equal "u:Signature de l'acheteur, Zoë", PdfObjects.new(signed).of_type("/Annot").first["/TU"]
    assert_silent { ua.call.sign(certificate:, key:, tooltip: "Signature de Zoë".b) }
    assert_match(/tooltip is/, assert_raises(ArgumentError) { document.sign(certificate:, key:, tooltip: "Sign\xE9".b) }.message)
  end

  def test_a_key_kept_elsewhere_signs_through_a_signer
    key = OpenSSL::PKey::EC.generate("prime256v1")
    _, authority = self_signed("Example CA", authority: true)
    certificate = certificate("Alice Martin", key, nil, key)
    digests = []
    signer = ->(digest) { digests << digest && key.sign_raw("SHA256", digest) }
    pdf = Gamba.document { |document| document.text "Contract" }.sign(certificate:, signer:, chain: [authority]).to_s

    assert_match(/Signature is Valid/, pdfsig(pdf))
    assert_equal [32], digests.map(&:bytesize)
    assert_equal [certificate, authority].map(&:to_der), OpenSSL::PKCS7.new(signature_bytes(pdf)).certificates.map(&:to_der)
    assert_raises(ArgumentError) { Gamba.document { _1.text "Contract" }.sign(certificate:, signer: ->(_) { 42 }).to_s }
  end

  def test_a_timestamp_from_the_authority_makes_it_pades_b_t
    key, certificate = self_signed("Alice Martin")
    authority = TimestampAuthority.new
    requests = []
    transport = ->(request) { requests << request && authority.respond(request) }
    pdf = Gamba.document { |document| document.text "Contract" }.sign(certificate:, key:, timestamp: transport).to_s
    signer_info = OpenSSL::ASN1.decode(signature_bytes(pdf)).value[1].value[0].value[4].value[0]
    unsigned = signer_info.value.last
    token = unsigned.value[0].value[1].value[0]
    # The token's SignedData holds the TSTInfo in its encapsulated content.
    stamped = OpenSSL::Timestamp::TokenInfo.new(token.value[1].value[0].value[2].value[1].value[0].value)
    signature = signer_info.value[5].value

    assert_match(/Signature is Valid/, pdfsig(pdf))
    assert_equal 1, requests.size
    assert_equal "1.2.840.113549.1.9.16.2.14", unsigned.value[0].value[0].oid
    assert_equal OpenSSL::Digest.digest("SHA256", signature), stamped.message_imprint
  end

  def test_a_timestamp_authority_that_refuses_or_stamps_another_digest_raises
    key, certificate = self_signed("Alice Martin")
    authority = TimestampAuthority.new
    other = ->(request) { authority.respond(OpenSSL::Timestamp::Request.new(request).tap { _1.message_imprint = "\0".b * 32 }.to_der) }

    [->(_) { "not a response" }, other, "ftp://tsa.example.com"].each do |timestamp|
      assert_raises(ArgumentError) { Gamba.document { _1.text "Contract" }.sign(certificate:, key:, timestamp:).to_s }
    end
    assert_raises(ArgumentError) { Gamba.document.sign(certificate:, key:, timestamp: 42) }
  end

  def test_an_existing_pdf_is_signed_by_appending_to_its_bytes
    key, certificate = self_signed("Alice Martin")
    original = Gamba.document { |document| document.text "Contract" }.to_s
    [original, qpdf(original, "--object-streams=disable")].each do |pdf|
      signed = Gamba.sign(pdf, certificate:, key:, reason: "Approval")
      report = pdfsig(signed)

      assert signed.start_with?(pdf)
      assert_match(/Signature Type: ETSI.CAdES.detached/, report)
      assert_match(/Total document signed/, report)
      assert_match(/Signature is Valid/, report)
      assert_equal 1, Gamba.page_count(signed)
      assert_match(/No syntax or stream encoding errors/, qpdf_check(signed))
    end
  end

  def test_a_signed_pdf_signed_again_keeps_both_signatures_valid
    alice_key, alice = self_signed("Alice Martin")
    bob_key, bob = self_signed("Bob Durand")
    document = Prawn::Document.new { text_field "Signature1", at: [0, 700], width: 100, height: 20 }
    document.sign(certificate: alice, key: alice_key)
    signed = Gamba.sign(Gamba.sign(document.render, certificate: bob, key: bob_key), certificate: alice, key: alice_key, timestamp: ->(request) { TimestampAuthority.new.respond(request) })
    report = pdfsig(signed)
    objects = PdfObjects.new(signed)

    assert_equal 3, report.scan("Signature is Valid").size
    assert_equal ["Alice Martin", "Bob Durand", "Alice Martin"], report.scan(/Common Name: (.+)/).flatten
    assert_equal %w[Signature1 Signature2 Signature3 Signature4], objects.value(objects.catalog["/AcroForm"])["/Fields"].map { objects.value(_1)["/T"].delete_prefix("u:") }
    tampered = signed.dup
    tampered[tampered.index("%PDF-") + 7] = "9"
    assert_equal 0, pdfsig(tampered).scan("Signature is Valid").size
  end

  def test_an_encrypted_document_is_signed_its_signature_in_clear
    key, certificate = self_signed("Alice Martin")
    [:rc4_40, :aes_256].each do |algorithm|
      document = Prawn::Document.new { text "Payslip" }
      document.encrypt_document(user_password: "alice", owner_password: "owner", algorithm:)
      document.sign(certificate:, key:, reason: "Approval")
      pdf = document.render
      report = Dir.mktmpdir do |directory|
        File.binwrite(File.join(directory, "signed.pdf"), pdf)
        Open3.capture2e("pdfsig", "-opw", "owner", File.join(directory, "signed.pdf")).first
      end

      assert_match(/Signature is Valid/, report, algorithm)
      assert_match(/Common Name: Alice Martin/, report, algorithm)
      refute_includes pdf, "Approval"
      assert_equal "Payslip", pdftotext(pdf, "alice").strip
    end
  end

  def test_an_existing_pdf_is_signed_visibly_on_the_page_asked_and_signed_again
    alice_key, alice = self_signed("Alice Martin")
    bob_key, bob = self_signed("Bob Durand")
    original = Prawn::Document.new do
      text "Contract"
      start_new_page
    end.render
    signed = Gamba.sign(original, certificate: alice, key: alice_key, reason: "Approval", location: "Paris", appearance: {page: 2, at: [360, 140], width: 200, height: 50})
    signed = Gamba.sign(signed, certificate: bob, key: bob_key, appearance: {at: [36, 140]})
    signed = Gamba.sign(signed, certificate: alice, key: alice_key)
    objects = PdfObjects.new(signed)
    widgets = objects.pages.map { |page| Array(objects.value(page)["/Annots"]).map { objects.value(_1) } }

    assert signed.start_with?(original)
    assert_equal 3, pdfsig(signed).scan("Signature is Valid").size
    assert_match(/No syntax or stream encoding errors/, qpdf_check(signed))
    assert_equal [[36, 90, 216, 140], [0, 0, 0, 0]], widgets.first.map { _1["/Rect"] }
    assert_equal [[360, 90, 560, 140]], widgets.last.map { _1["/Rect"] }
    assert_includes pdftotext(signed, "", page: 1), "Signed by Bob Durand"
    ["Signed by Alice Martin", "Reason: Approval", "Location: Paris"].each { assert_includes pdftotext(signed, "", page: 2), _1 }
    assert_raises(ArgumentError) { Gamba.sign(original, certificate: alice, key: alice_key, appearance: {page: 3, at: [0, 100]}) }
    assert_raises(ArgumentError) { Gamba.sign(original, certificate: alice, key: alice_key, appearance: {at: [0, 100], color: "red"}) }
  end

  def test_an_existing_encrypted_pdf_is_signed_with_its_key_its_signature_in_clear
    key, certificate = self_signed("Alice Martin")
    original = Gamba.document { |document| document.text "Payslip" }.to_s
    sources = %i[rc4_40 aes_256].to_h do |algorithm|
      [algorithm, Prawn::Document.new { text "Payslip" }.tap { _1.encrypt_document(user_password: "alice", owner_password: "owner", algorithm:) }.render]
    end
    sources[:rc4_128] = qpdf(original, "--allow-weak-crypto", "--encrypt", "alice", "owner", "128", "--use-aes=n", "--")
    sources[:aes_128] = qpdf(original, "--encrypt", "alice", "owner", "128", "--use-aes=y", "--")
    sources[:aes_256_object_streams] = qpdf(original, "--object-streams=generate", "--encrypt", "alice", "owner", "256", "--")
    sources.each do |name, source|
      signed = Gamba.sign(source, certificate:, key:, password: "alice", reason: "Approval", appearance: {at: [36, 140]})
      signed = Gamba.sign(signed, certificate:, key:, password: "owner", reason: "Second")
      report = pdfsig(signed, "-opw", "owner")

      assert signed.start_with?(source), name
      assert_equal 2, report.scan("Signature is Valid").size, "#{name}: #{report}"
      assert_match(/No syntax or stream encoding errors/, qpdf_check(signed, "--password=alice"), name)
      refute_includes signed, "Approval", name
      assert_includes pdftotext(signed, "alice"), "Reason: Approval", name
      assert_includes qpdf(signed, "--password=alice", "--decrypt", "--qdf", "--object-streams=disable"), "/Reason (Second)", name
    end
  end

  def test_an_encrypted_pdf_whose_permissions_forbid_annotating_signs_only_with_its_owner_password
    key, certificate = self_signed("Alice Martin")
    locked = Prawn::Document.new { text "Payslip" }
    locked.encrypt_document(user_password: "alice", owner_password: "owner", algorithm: :aes_256, permissions: {modify_annotations: false})
    pdf = locked.render

    assert_raises(Prawn::Errors::EncryptedPDF) { Gamba.sign(pdf, certificate:, key:, password: "alice") }
    assert_raises(Prawn::Errors::EncryptedPDF) { Gamba.sign(pdf, certificate:, key:, password: "mallory") }
    assert_raises(Prawn::Errors::EncryptedPDF) { Gamba.sign(pdf, certificate:, key:) }
    assert_match(/Signature is Valid/, pdfsig(Gamba.sign(pdf, certificate:, key:, password: "owner"), "-opw", "owner"))
  end

  def test_what_cannot_sign_an_existing_pdf_raises
    key, certificate = self_signed("Alice Martin")
    pdf = Gamba.document { |document| document.text "Contract" }.to_s

    assert_match(/Signature is Valid/, pdfsig(Gamba.sign(Prawn::Document.new.tap(&:encrypt_document).render, certificate:, key:)))
    assert_raises(Prawn::Errors::EncryptedPDF) { Gamba.sign(Prawn::Document.new.tap { _1.encrypt_document(user_password: "alice") }.render, certificate:, key:) }
    assert_raises(Prawn::Errors::MalformedPDF) { Gamba.sign(pdf.sub(/startxref\s+\d+/, "startxref\n7"), certificate:, key:) }
    assert_raises(Prawn::Errors::MalformedPDF) { Gamba.sign("not a PDF", certificate:, key:) }
    assert_raises(ArgumentError) { Gamba.sign(pdf, certificate:) }
    assert_raises(ArgumentError) { Gamba.sign(pdf, certificate:, key:, password: nil) }
  end

  def test_what_cannot_sign_raises
    key, certificate = self_signed("Alice Martin")
    other_key = OpenSSL::PKey::RSA.new(2048)
    document = Prawn::Document.new

    assert_raises(ArgumentError) { document.sign(certificate: "alice.pem", key:) }
    assert_raises(ArgumentError) { document.sign(certificate:, key: other_key) }
    assert_raises(ArgumentError) { document.sign(certificate:, key:, chain: ["ca.pem"]) }
    assert_raises(ArgumentError) { document.sign(certificate:) }
    assert_raises(ArgumentError) { document.sign(certificate:, key:, signer: ->(_) {}) }
    assert_raises(ArgumentError) { document.sign(certificate:, signer: "hsm") }
  end

  private

  # An RFC 3161 authority answering in the process, with a certificate for timestamping only.
  class TimestampAuthority
    def initialize
      @key = OpenSSL::PKey::RSA.new(2048)
      @certificate = OpenSSL::X509::Certificate.new
      @certificate.version = 2
      @certificate.serial = 1
      @certificate.subject = @certificate.issuer = OpenSSL::X509::Name.parse("/CN=Example TSA")
      @certificate.public_key = @key.public_key
      @certificate.not_before = Time.now - 60
      @certificate.not_after = Time.now + 3600
      extensions = OpenSSL::X509::ExtensionFactory.new(@certificate, @certificate)
      @certificate.add_extension(extensions.create_extension("extendedKeyUsage", "timeStamping", true))
      @certificate.sign(@key, OpenSSL::Digest.new("SHA256"))
    end

    def respond(request)
      factory = OpenSSL::Timestamp::Factory.new
      factory.gen_time = Time.now
      factory.serial_number = 1
      factory.allowed_digests = ["sha256"]
      factory.default_policy_id = "1.2.3.4"
      factory.create_timestamp(@key, @certificate, OpenSSL::Timestamp::Request.new(request)).to_der
    end
  end

  def self_signed(name, authority: false)
    key = OpenSSL::PKey::RSA.new(2048)
    [key, certificate(name, key.public_key, nil, key, authority:)]
  end

  def certificate(name, public_key, issuer, issuer_key, authority: false, subject: OpenSSL::X509::Name.parse("/CN=#{name}/O=Example"))
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = rand(1 << 32)
    certificate.subject = subject
    certificate.issuer = issuer ? issuer.subject : certificate.subject
    certificate.public_key = public_key
    certificate.not_before = Time.now - 60
    certificate.not_after = Time.now + 3600
    extensions = OpenSSL::X509::ExtensionFactory.new(issuer || certificate, certificate)
    certificate.add_extension(extensions.create_extension("basicConstraints", authority ? "CA:TRUE" : "CA:FALSE", true))
    certificate.add_extension(extensions.create_extension("keyUsage", authority ? "keyCertSign" : "digitalSignature,nonRepudiation", true))
    certificate.sign(issuer_key, OpenSSL::Digest.new("SHA256"))
    certificate
  end

  def pdftotext(pdf, password, page: nil)
    Dir.mktmpdir do |directory|
      File.binwrite(File.join(directory, "signed.pdf"), pdf)
      pages = page ? ["-f", page.to_s, "-l", page.to_s] : []
      Open3.capture2("pdftotext", "-upw", password, *pages, File.join(directory, "signed.pdf"), "-").first
    end
  end

  def qpdf(pdf, *options)
    Dir.mktmpdir do |directory|
      File.binwrite(File.join(directory, "in.pdf"), pdf)
      system("qpdf", *options, File.join(directory, "in.pdf"), File.join(directory, "out.pdf"), exception: true)
      File.binread(File.join(directory, "out.pdf"))
    end
  end

  def qpdf_check(pdf, *options)
    Dir.mktmpdir do |directory|
      File.binwrite(File.join(directory, "signed.pdf"), pdf)
      Open3.capture2e("qpdf", *options, "--check", File.join(directory, "signed.pdf")).first
    end
  end

  def pdfsig(pdf, *options)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "signed.pdf")
      File.binwrite(path, pdf)
      Open3.capture2e("pdfsig", *options, path).first
    end
  end

  # The DER signature in its reserved room, as long as its own header says: it may end with a zero byte itself.
  def signature_bytes(pdf)
    room = [pdf[%r{/Contents <(\h+)>}, 1]].pack("H*")
    first = room.getbyte(1)
    return room.byteslice(0, 2 + first) if first < 0x80

    count = first & 0x7F
    length = room.byteslice(2, count).bytes.reduce(0) { |sum, byte| (sum << 8) | byte }
    room.byteslice(0, 2 + count + length)
  end
end
