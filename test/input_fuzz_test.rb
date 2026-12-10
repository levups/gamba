# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/corrupt_inputs"
require_relative "support/rexml_trees"
require_relative "support/cmyk_profile"
require "gamba/prawn"
require "gamba/svg"
require "timeout"
require "open3"

# Images (with ICC profiles of their own), fonts, PDFs, ICC profiles, SVGs and SVG stylesheets to draw or sign may come from users: corrupted ones must render
# or fail with an error Gamba names, never crash inside a parser, hang or exhaust memory. INPUT_FUZZ_SEED and INPUT_FUZZ_CASES choose them.
class InputFuzzTest < Minitest::Test
  SEED = Integer(ENV.fetch("INPUT_FUZZ_SEED", "20261102"))
  CASES = Integer(ENV.fetch("INPUT_FUZZ_CASES", "200"))
  SECONDS_PER_CASE = 10
  # CannotFit: a corrupted advance width can make a glyph wider than the page, as Prawn reports it.
  EXPECTED_ERRORS = [
    Prawn::Errors::UnsupportedImageType, Prawn::Images::JPG::FormatError, Gamba::TrueType::Error,
    Prawn::Errors::IncompatibleStringEncoding, Prawn::Errors::CannotFit, Prawn::Errors::MalformedPDF, Prawn::Errors::EncryptedPDF
  ].freeze
  DATA_DIRECTORY = File.join(Oracle::ROOT, "corpus/cache/prawn/data")
  SVG_DIRECTORY = File.join(Oracle::ROOT, "corpus/cache/prawn-svg/spec")
  FIXTURE_FONTS = File.join(Oracle::ROOT, "test/fixtures/fonts")
  FIXTURE_IMAGES = File.join(Oracle::ROOT, "test/fixtures/images")
  # What XML does not allow in a document, so that the stylesheet, not the SVG around it, is what fails.
  XML_FORBIDDEN = "\u0000-\u0008\u000B\u000C\u000E-\u001F"
  # Gamba.sign signs a corrupted PDF or refuses it, and an output intent takes a corrupted profile or refuses it:
  # these are the refusals that are not MalformedPDF.
  REFUSALS = ["a PDF to sign needs a page", "output_intent's profile"].freeze
  NO_PAGES = "no pages to combine"
  # What Gamba.combine and Gamba.split may raise on a corrupted source.
  DAMAGE_ERRORS = [Prawn::Errors::MalformedPDF, Prawn::Errors::EncryptedPDF].freeze
  QPDF_SUMMARY = /\Aqpdf: (?:operation succeeded with warnings|errors detected)/
  ROTATIONS = [nil, 0, 90, 180, 270, 360, -90, 450].freeze
  OUTLINES = [nil, nil, "Alice’s file", "Post (1) <draft>"].freeze
  # Each option Gamba.combine refuses, with the start of the message it refuses it with.
  REFUSED_OPTIONS = {
    {pages: 0} => "pages [0]:", {pages: [-1]} => "pages [-1]:", {pages: 99} => "pages [99]:", {pages: "1"} => 'pages is "1":',
    {pages: 1.5} => "pages is 1.5:", {rotate: 45} => "rotate is 45:", {rotate: "90"} => 'rotate is "90":',
    {rotate: nil} => "rotate is nil:", {outline: ""} => 'outline is "":', {outline: :report} => "outline is :report:"
  }.freeze
  # What qpdf --check reports of the streams of a corrupted source: Gamba copies them as they were encoded.
  COPIED_STREAM_DAMAGE = /content stream|decoding stream|stream will be re-processed|\(content, offset \d+\)|input stream is complete|stream or an array of streams|non-stream in an array of streams/
  QPDF = system("qpdf", "--version", out: File::NULL, err: File::NULL)
  SIGNER = OpenSSL::PKey::EC.generate("prime256v1").then do |key|
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = 1
    certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse("/CN=Alice Martin")
    certificate.public_key = key
    certificate.not_before = Time.now
    certificate.not_after = Time.now + 3600
    certificate.sign(key, OpenSSL::Digest.new("SHA256"))
    {certificate:, key:}
  end

  def test_corrupted_images_fonts_and_pdfs_fail_cleanly
    skip CORPUS_MISSING_MESSAGE unless File.directory?(DATA_DIRECTORY)

    samples = Dir["#{DATA_DIRECTORY}/images/*.{png,jpg}"] + Dir["#{DATA_DIRECTORY}/fonts/*.{ttf,otf}"] + Dir["#{FIXTURE_FONTS}/*.{woff2,ttf,otf}"]
    corrupter = CorruptInputs.new(SEED)
    picker = Random.new(SEED)
    failures = []
    Dir.mktmpdir do |directory|
      samples += pdf_samples(directory) + icc_samples(directory) + profiled_image_samples(directory)
      CASES.times do |index|
        sample = samples.sample(random: picker)
        path = File.join(directory, "case_#{index}#{File.extname(sample)}")
        bytes = File.binread(sample)
        File.binwrite(path, (sample.end_with?(".icc") && picker.rand(2).zero?) ? corrupter.corrupt_words(bytes) : corrupter.corrupt(bytes))
        failure = unclean_failure(path)
        failures << "case #{index} from #{File.basename(sample)}: #{failure}" if failure
      end
    end
    assert_empty failures, "seed #{SEED}"
  end

  # The stylesheets of prawn-svg's samples, corrupted, read by Prawn::SVG::CSS::Parser with their @import rules
  # followed on disk, then applied to the elements their selectors name.
  def test_corrupted_svg_stylesheets_render_cleanly
    skip CORPUS_MISSING_MESSAGE unless File.directory?(SVG_DIRECTORY)

    stylesheets = Dir["#{SVG_DIRECTORY}/sample_svg/*.svg"].flat_map { File.read(_1).scan(%r{<style[^>]*>(.*?)</style>}m).flatten }
    stylesheets += Dir["#{SVG_DIRECTORY}/sample_css/*.css"].map { File.read(_1) }
    corrupter = CorruptInputs.new(SEED)
    picker = Random.new(SEED)
    failures = CASES.times.filter_map do |index|
      stylesheet = corrupter.corrupt(stylesheets.sample(random: picker)).force_encoding(Encoding::UTF_8).scrub(" ").tr(XML_FORBIDDEN, " ")
      failure = attempt { draw_svg(stylesheet) }
      "case #{index}: #{failure}" if failure
    end
    assert_empty failures, "seed #{SEED}"
  end

  # prawn-svg's samples, corrupted: Prawn::SVG::XMLParser parses each as REXML does, and each draws or fails with
  # InvalidSVGData.
  def test_corrupted_svg_documents_parse_as_rexml_does_and_render_cleanly
    skip CORPUS_MISSING_MESSAGE unless File.directory?(SVG_DIRECTORY)

    samples = Oracle.sample_svgs
    corrupter = CorruptInputs.new(SEED)
    picker = Random.new(SEED)
    expected = EXPECTED_ERRORS + [Prawn::SVG::Document::InvalidSVGData]
    failures = CASES.times.filter_map do |index|
      sample = samples.sample(random: picker)
      data = corrupter.corrupt(File.binread(sample))
      next "case #{index} from #{File.basename(sample)}: parsed unlike REXML" unless RexmlTrees.outcome { REXML::Document.new(data) } == RexmlTrees.outcome { Prawn::SVG::XMLParser.parse(data) }

      _, failure = outcome(refusals: [], expected:) { Prawn::Document.new { svg data, enable_file_requests_with_root: SVG_DIRECTORY }.render }
      "case #{index} from #{File.basename(sample)}: #{failure}" if failure.is_a?(String)
    end
    assert_empty failures, "seed #{SEED}"
  end

  # PDFs with bookmarks, links, fields and tags, corrupted or not, combined with random pages, turns and outline
  # titles, or split: each call gives a PDF qpdf --check accepts, with the pages asked for, or fails with an error Gamba
  # names. Clean sources must give a PDF when they choose pages and options Gamba takes, and otherwise the refusal
  # those call for.
  def test_corrupted_pdfs_combine_and_split_cleanly
    skip CORPUS_MISSING_MESSAGE unless File.directory?(DATA_DIRECTORY)
    warn "qpdf is missing (brew install qpdf): combined PDFs are not checked with it" unless QPDF

    samples = combine_samples
    corrupter = CorruptInputs.new(SEED)
    picker = Random.new(SEED)
    failures = CASES.times.filter_map do |index|
      described = Array.new(picker.rand(1..3)) do
        name = samples.keys.sample(random: picker)
        pdf, count = samples.fetch(name)
        corrupted = picker.rand(3).zero?
        source = {pdf: corrupted ? corrupter.corrupt(pdf) : pdf, pages: random_pages(count, picker), rotate: ROTATIONS.sample(random: picker),
                  outline: OUTLINES.sample(random: picker)}.compact
        refused, refusal = REFUSED_OPTIONS.to_a.sample(random: picker) if picker.rand(10).zero?
        source.merge!(refused) if refused
        [source, source.except(:pdf).merge(sample: name, corrupted:, refusal:, selected: corrupted ? nil : selected_pages(source[:pages], count)).compact]
      end
      sources, descriptions = described.transpose
      if picker.rand(4).zero?
        every = picker.rand(1..3)
        failure = split_failure(sources.first[:pdf], every, corrupted: descriptions.first[:corrupted])
        "case #{index}, split every #{every} of #{descriptions.first.slice(:sample, :corrupted)}: #{failure}" if failure
      else
        options = {page_size: [nil, "A4", [288, 432]].sample(random: picker), orientation: [nil, :portrait, :landscape].sample(random: picker)}
        failure = combine_failure(sources, options, descriptions)
        "case #{index}, combine #{descriptions.map { _1.except(:selected) }.inspect} #{options.inspect}: #{failure}" if failure
      end
    end
    assert_empty failures, "seed #{SEED}"
  end

  # Text from users drawn with direction: :auto: directional formatting characters unbalanced or alone, empty
  # fragments, fragments with their own direction, a built-in font falling back on a TrueType one.
  def test_text_drawn_with_direction_auto_renders_or_fails_cleanly
    skip CORPUS_MISSING_MESSAGE unless File.directory?(DATA_DIRECTORY)

    pieces = ["שלום", "עולם", "مرحبا", "Alice", "Post", "123", "٣٤", "(", ")", "[", "]", " ", "  ", ",", ".", "-", "\u00AD", "\u200B",
      "\n", "\t", "\u200E", "\u200F", "\u061C", *("\u202A".."\u202E"), *("\u2066".."\u2069"), ""]
    picker = Random.new(SEED)
    failures = CASES.times.filter_map do |index|
      fragments = Array.new(picker.rand(1..6)) do
        {text: Array.new(picker.rand(0..8)) { pieces.sample(random: picker) }.join, direction: [nil, nil, :ltr, :rtl, :auto].sample(random: picker),
         color: [nil, "FF0000"].sample(random: picker)}.compact
      end
      options = {width: picker.rand(5.0..300.0), height: [nil, 10, 40].sample(random: picker), align: [nil, :left, :right, :center, :justify].sample(random: picker),
                 character_spacing: [0, 2, -1].sample(random: picker), hyphenate: [nil, "en"].sample(random: picker)}.compact
      built_in = picker.rand(2).zero?
      failure = attempt do
        pdf = Prawn::Document.new
        pdf.font_families.update("DejaVu" => {normal: File.join(DATA_DIRECTORY, "fonts/DejaVuSans.ttf")})
        built_in ? pdf.fallback_fonts(["DejaVu"]) : pdf.font("DejaVu")
        Prawn::Text::Formatted::Box.new(fragments, {document: pdf, at: [0, 700], direction: :auto, **options}).render
        pdf.render
      end
      "case #{index}, #{fragments.inspect} #{options.inspect}#{" built-in font" if built_in}: #{failure}" if failure
    end
    assert_empty failures, "seed #{SEED}"
  end

  private

  # Each with its number of pages: bookmarks and a named link destination, fields over two pages, a tagged document.
  def combine_samples
    linked = Prawn::Document.new(compress: true) do
      text "alice 1"
      start_new_page
      text "alice 2"
      add_dest("second", dest_fit(state.page))
      start_new_page
      text "alice 3"
      go_to_page(1)
      link_annotation([0, 0, 100, 100], Subtype: :Link, Dest: PDF::Core::LiteralString.new("second"))
      outline.define { section("Alice", destination: 1) { page(title: "Second", destination: 2) } }
    end.render
    form = Prawn::Document.new do
      text_field "name", at: [0, 700], width: 100, height: 20, value: "Bob"
      start_new_page
      check_box "agree", at: [0, 700], checked: true
    end.render
    {"linked" => [linked, 3], "form" => [form, 2], "tagged" => [tagged_sample, 2]}
  end

  def tagged_sample
    document = Gamba.document(pdf: :ua, lang: "en", info: {Title: "Post"})
    document.register_font "DejaVu", normal: "#{DATA_DIRECTORY}/fonts/DejaVuSans.ttf"
    document.style :default, font: "DejaVu"
    document.text "Post", role: :h1
    document.text "Alice wrote it."
    document.page_break
    document.text "Comments", role: :h1
    document.to_s
  end

  # Pages of the file before corruption, a page twice or none at all included.
  def random_pages(count, random)
    case random.rand(4)
    when 0 then nil
    when 1 then random.rand(1..count)
    when 2 then (first = random.rand(1..count))..random.rand((first - 1)..count)
    else Array.new(random.rand(0..4)) { random.rand(1..count) }
    end
  end

  def selected_pages(pages, count)
    case pages
    when nil then count
    when Range then pages.count
    else Array(pages).size
    end
  end

  # Clean sources refuse exactly as their options or their empty selection call for, and otherwise give a PDF: any
  # other error is a finding. A corrupted one may make the call fail as damaged, or choose pages it no longer has; the
  # clean sources beside it must still combine on their own.
  def combine_failure(sources, options, descriptions)
    corrupted = descriptions.any? { _1[:corrupted] }
    refusal = descriptions.filter_map { _1[:refusal] }.first
    refusal ||= NO_PAGES unless corrupted || descriptions.sum { _1[:selected] }.positive?
    refusals = corrupted ? ["pages ", NO_PAGES, refusal].compact : [refusal].compact
    combined, error = outcome(refusals:, expected: corrupted ? DAMAGE_ERRORS : []) { Gamba.combine(sources, **options) }
    return error if error.is_a?(String)
    return clean_sources_failure(sources.zip(descriptions), options) if DAMAGE_ERRORS.any? { error.is_a?(_1) }
    return if error
    return "accepted what it refuses with #{refusal.inspect}" if refusal

    pages = Gamba.page_count(combined)
    expected_pages = sources.sum { selected_pages(_1[:pages], Gamba.page_count(_1[:pdf])) }
    return "#{pages} pages instead of #{expected_pages}" unless pages == expected_pages

    qpdf_problem(combined, sources.zip(descriptions).filter_map { |source, description| source[:pdf] if description[:corrupted] })
  rescue => exception
    "reading the result: #{exception.class}: #{exception.message[0, 100]} at #{exception.backtrace.first}"
  end

  def clean_sources_failure(described, options)
    clean = described.reject { |_, description| description[:corrupted] }
    return if clean.empty? || clean.any? { |_, description| description[:refusal] } || clean.sum { |_, description| description[:selected] }.zero?

    _, error = outcome(refusals: [], expected: []) { Gamba.combine(clean.map(&:first), **options) }
    "the clean sources alone fail: #{error}" if error
  end

  def split_failure(pdf, every, corrupted:)
    parts, error = outcome(refusals: [], expected: corrupted ? DAMAGE_ERRORS : []) { Gamba.split(pdf, every:) }
    return error if error.is_a?(String)
    return if error

    pages = parts.map { Gamba.page_count(_1) }
    expected_pages = (1..Gamba.page_count(pdf)).each_slice(every).map(&:size)
    return "parts of #{pages} pages instead of #{expected_pages}" unless pages == expected_pages

    parts.filter_map { qpdf_problem(_1, corrupted ? [pdf] : []) }.first
  rescue => exception
    "reading the result: #{exception.class}: #{exception.message[0, 100]} at #{exception.backtrace.first}"
  end

  # Every problem qpdf --check finds, but the damage of a stream copied as it was from a corrupted source.
  def qpdf_problem(pdf, corrupted_sources)
    return unless QPDF

    Tempfile.create(["combined", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.close
      output, status = Open3.capture2e("qpdf", "--check", file.path)
      next if status.success?

      reader = PDF::Core::Reader.new(pdf)
      problems = output.lines.grep(/\A(?:WARNING|ERROR|qpdf:)/).grep_v(QPDF_SUMMARY)
      problems = problems.reject { copied_damage?(_1, pdf, reader, corrupted_sources) }
      "qpdf --check: #{problems.first(3).join.strip}" unless problems.empty?
    end
  end

  # Whether the line reports damage in a stream whose bytes come as they are from a corrupted source, compressed
  # again by the writer when the corruption broke their /Filter, or in /Contents that a corrupted source pointed at
  # something else than streams.
  def copied_damage?(line, pdf, reader, corrupted_sources)
    return false if corrupted_sources.empty? || !line.match?(COPIED_STREAM_DAMAGE)

    numbers = line.scan(/(?:object|stream) (\d+) \d+/).flatten.map(&:to_i)
    numbers << pdf.byteslice(0, Integer($1)).scan(/(\d+) \d+ obj\b/).last&.first.to_i if line =~ /\.pdf \(offset (\d+)\)/
    numbers.any? do |number|
      value = reader.object(number)
      case value
      when PDF::Core::Reader::Stream
        copies = [value.data.b, inflated(value.data)].compact
        corrupted_sources.any? { |source| copies.any? { source.b.include?(_1) } }
      when Hash then Array(reader.resolve(value[:Contents])).any? { !reader.resolve(_1).is_a?(PDF::Core::Reader::Stream) }
      else false
      end
    end
  end

  def inflated(bytes)
    Zlib::Inflate.inflate(bytes).b
  rescue Zlib::Error
    nil
  end

  # The value of the block and nil, or nil and what it raised: an error of the expected classes, an ArgumentError
  # whose message starts with one of the refusals, or else a description of the failure.
  def outcome(refusals:, expected:)
    [Timeout.timeout(SECONDS_PER_CASE) { yield }, nil]
  rescue *expected => exception
    [nil, exception]
  rescue Timeout::Error
    [nil, "took more than #{SECONDS_PER_CASE} s"]
  rescue StandardError, NoMemoryError, SystemStackError => exception
    # Prawn's own error for a JPEG of 2 or 5+ channels, kept as is.
    return [nil, exception] if exception.instance_of?(ArgumentError) && exception.message == "JPG uses an unsupported number of channels"
    return [nil, exception] if exception.instance_of?(ArgumentError) && exception.message.start_with?(*refusals)

    [nil, "#{exception.class}: #{exception.message[0, 100]} at #{exception.backtrace.first}"]
  end

  def draw_svg(stylesheet)
    body = %w[a b imported nested heading].map { %(<rect class="#{_1}" id="#{_1}" width="10" height="10"/><text class="#{_1}">Post</text>) }.join
    data = %(<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100"><style>#{stylesheet.encode(xml: :text)}</style>#{body}</svg>)
    Prawn::Document.new { svg data, enable_file_requests_with_root: SVG_DIRECTORY }.render
  end

  # PDFs Gamba wrote, as pages to draw on: text in a TrueType subset, an image, compressed or not.
  def pdf_samples(directory)
    [true, false].map do |compress|
      path = File.join(directory, "sample_#{compress}.pdf")
      Prawn::Document.new(compress:) do
        font "#{DATA_DIRECTORY}/fonts/DejaVuSans.ttf"
        text "Letterhead, café"
        image "#{DATA_DIRECTORY}/images/dice.png", width: 50
      end.render_file(path)
      path
    end
  end

  # ICC profiles, as output intents: a CMYK printer's, ICC 2 and 4, and Gamba's sRGB.
  def icc_samples(directory)
    {cmyk_2: CmykProfile.bytes, cmyk_4: CmykProfile.bytes(version: 0x04200000), srgb: Gamba::PdfA::SrgbProfile.bytes}.map do |name, bytes|
      File.join(directory, "#{name}.icc").tap { File.binwrite(_1, bytes) }
    end
  end

  # Small images carrying an ICC profile, so that most corruptions land in the profile: a CMYK JPEG with its profile
  # over three APP2 segments, an RGB JPEG, and a PNG with an iCCP chunk.
  def profiled_image_samples(directory)
    cmyk = CmykProfile.bytes
    srgb = Gamba::PdfA::SrgbProfile.bytes
    app2 = ->(piece, number, count) { [0xFF, 0xE2, piece.bytesize + 16, "ICC_PROFILE", number, count].pack("CCn a12 CC") + piece }
    jpeg = ->(name, segments) { File.binread(File.join(FIXTURE_IMAGES, name)).then { _1.byteslice(0, 2) + segments + _1.byteslice(2..) } }
    third = (cmyk.bytesize / 3) + 1
    chunk = ->(type, data) { [data.bytesize, type].pack("Na4") + data + [Zlib.crc32(type + data)].pack("N") }
    png = "\x89PNG\r\n\x1A\n".b + chunk.call("IHDR", [2, 2, 8, 2, 0, 0, 0].pack("NNCCCCC")) +
      chunk.call("iCCP", "sRGB\x00\x00".b + Zlib::Deflate.deflate(srgb)) + chunk.call("IDAT", Zlib::Deflate.deflate("\x00\x7F\x7F\x7F\x7F\x7F\x7F".b * 2)) + chunk.call("IEND", "".b)
    {
      "profiled_cmyk.jpg" => jpeg.call("cmyk.jpg", Array.new(3) { app2.call(cmyk.byteslice(_1 * third, third), _1 + 1, 3) }.join),
      "profiled_rgb.jpg" => jpeg.call("rgb.jpg", app2.call(srgb, 1, 1)),
      "profiled.png" => png
    }.map { |name, bytes| File.join(directory, name).tap { File.binwrite(_1, bytes) } }
  end

  # Drawn, and a PDF also signed: each must succeed or fail cleanly.
  def unclean_failure(path)
    failure = attempt { draw(path) }
    failure ||= attempt { Gamba.sign(File.binread(path), **SIGNER) } if path.end_with?(".pdf")
    failure
  end

  def draw(path)
    return Prawn::Document.new(output_intent: path).render if path.end_with?(".icc")

    # Images keep their profiles: the same parsing as without, and the profiles' besides.
    Prawn::Document.new(image_profiles: true) do
      if path.end_with?(".png", ".jpg")
        image path, width: 100
      elsif path.end_with?(".pdf")
        pdf_page path, width: 100
      else
        font path
        text "Avocado, café €"
        # Its GSUB and GPOS tables too, read only for the features asked for.
        font path, features: %i[liga kern tnum smcp c2sc]
        text "Avocado 1,024 €"
      end
    end.render
  end

  # Errors of the expected classes, and ArgumentErrors whose message starts with one of the refusals, are clean.
  # Nil, or a description of an unclean failure.
  def attempt(&)
    _, error = outcome(refusals: REFUSALS, expected: EXPECTED_ERRORS, &)
    error if error.is_a?(String)
  end
end
