# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/corrupt_inputs"
require "gamba/prawn"
require "timeout"

# Images, fonts, PDFs and SVG stylesheets to draw or sign may come from users: corrupted ones must render or fail with an error Gamba names, never crash
# inside a parser, hang or exhaust memory. INPUT_FUZZ_SEED and INPUT_FUZZ_CASES choose them.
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
  # What XML does not allow in a document, so that the stylesheet, not the SVG around it, is what fails.
  XML_FORBIDDEN = "\u0000-\u0008\u000B\u000C\u000E-\u001F"
  # Gamba.sign signs a corrupted PDF or refuses it: these are the refusals that are not MalformedPDF.
  SIGNING_REFUSALS = ["a PDF to sign needs a page"].freeze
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

    samples = Dir["#{DATA_DIRECTORY}/images/*.{png,jpg}"] + Dir["#{DATA_DIRECTORY}/fonts/*.{ttf,otf}"] + Dir["#{FIXTURE_FONTS}/*.woff2"]
    corrupter = CorruptInputs.new(SEED)
    picker = Random.new(SEED)
    failures = []
    Dir.mktmpdir do |directory|
      samples += pdf_samples(directory)
      CASES.times do |index|
        sample = samples.sample(random: picker)
        path = File.join(directory, "case_#{index}#{File.extname(sample)}")
        File.binwrite(path, corrupter.corrupt(File.binread(sample)))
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

  private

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

  # Drawn, and a PDF also signed: each must succeed or fail cleanly.
  def unclean_failure(path)
    failure = attempt { draw(path) }
    failure ||= attempt { Gamba.sign(File.binread(path), **SIGNER) } if path.end_with?(".pdf")
    failure
  end

  def draw(path)
    Prawn::Document.new do
      if path.end_with?(".png", ".jpg")
        image path, width: 100
      elsif path.end_with?(".pdf")
        pdf_page path, width: 100
      else
        font path
        text "Avocado, café €"
      end
    end.render
  end

  def attempt
    Timeout.timeout(SECONDS_PER_CASE) { yield }
    nil
  rescue *EXPECTED_ERRORS
    nil
  rescue Timeout::Error
    "took more than #{SECONDS_PER_CASE} s"
  rescue StandardError, NoMemoryError, SystemStackError => exception
    # Prawn's own error for a JPEG of 2 or 5+ channels, kept as is.
    return if exception.instance_of?(ArgumentError) && exception.message == "JPG uses an unsupported number of channels"
    return if exception.instance_of?(ArgumentError) && exception.message.start_with?(*SIGNING_REFUSALS)

    "#{exception.class}: #{exception.message[0, 100]} at #{exception.backtrace.first}"
  end
end
