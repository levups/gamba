# frozen_string_literal: true

# Writes docs/reference.html, the reference of Gamba's own API, from script/reference.yml and the code: every method
# of test/contract/gamba.yml has its entry, its signature read from Method#parameters and its accepted options from the
# constants the code checks them against. Each example runs, and what it draws is a PNG in docs/reference/, named
# after the example and the content streams of its pages, so a change of the code that moves what an example draws
# renames its image. --check writes nothing and exits 1 if the page or an image is out of date. Needs corpus/cache
# for the fonts and images examples use, and mutool to draw the images.

require "cgi"
require "digest"
require "fileutils"
require "gamba/prawn"
require "open3"
require "rouge"
require "tmpdir"
require "yaml"

class ReferenceDocs
  ROOT = File.expand_path("..", __dir__)
  PAGE = File.join(ROOT, "docs/reference.html")
  IMAGES = File.join(ROOT, "docs/reference")
  ENTRIES = File.join(__dir__, "reference.yml")
  CONTRACT = File.join(ROOT, "test/contract/gamba.yml")
  GUIDE = File.join(ROOT, "docs/guide.html")
  DATA_DIRECTORY = File.join(ROOT, "corpus/cache/prawn/data")
  FILES = {"DejaVuSans.ttf" => "fonts/DejaVuSans.ttf", "DejaVuSans-Bold.ttf" => "fonts/DejaVuSans-Bold.ttf", "letterhead.jpg" => "images/letterhead.jpg"}.freeze
  METHOD = /\A(.+?)([.#])(\w+[=?!]?)\z/
  RECEIVERS = {
    "Gamba" => "Gamba", "Gamba::Document" => "document", "Gamba::Layout::Container" => "container", "Gamba::Layout::Canvas" => "canvas",
    "Prawn::Document" => "pdf", "Gamba::Invoice" => "invoice", "Gamba::Invoice::Line" => "line"
  }.freeze
  EXAMPLE_MARGIN = 18
  # Images drawn at twice the size they are shown, for screens that count two pixels to a point.
  RESOLUTION = 144
  FORMATTER = Rouge::Formatters::HTML.new

  Example = Struct.new(:id, :code, :pdf, :pages) do
    # The example and what its pages draw, decoded: the compressed bytes depend on the zlib Ruby is built with.
    def digest
      reader = Gamba::PDF::Core::Reader.new(pdf)
      digest = Digest::SHA256.new << code.b
      reader.pages.first(pages).each do |_reference, page|
        Array(reader.resolve(page[:Contents])).each { |stream| digest << "\0" << reader.decoded(reader.resolve(stream)) }
      end
      digest.hexdigest[0, 10]
    end

    def image_names
      @image_names ||= (1..pages).map { |page| "reference/#{id}-#{digest}#{"-#{page}" if pages > 1}.png" }
    end
  end

  def initialize
    @sections = YAML.load_file(ENTRIES)
    @guide_anchors = File.read(GUIDE, encoding: Encoding::UTF_8).scan(/ id="([^"]+)"/).flatten
    @examples = []
  end

  # The page, every example run; the images it names are in examples.
  def html
    check_coverage
    @html ||= render_page
  end

  def examples
    html
    @examples
  end

  def write
    page = html
    File.write(PAGE, page)
    FileUtils.mkdir_p(IMAGES)
    names = examples.flat_map(&:image_names)
    examples.each { |example| draw(example) unless example.image_names.all? { File.exist?(File.join(ROOT, "docs", _1)) } }
    (Dir[File.join(IMAGES, "*.png")] - names.map { File.join(ROOT, "docs", _1) }).each { File.delete(_1) }
  end

  # What is out of date, relative to docs/.
  def stale
    stale = []
    stale << "reference.html" unless File.exist?(PAGE) && File.read(PAGE, encoding: Encoding::UTF_8) == html
    names = examples.flat_map(&:image_names)
    stale.concat(names.reject { File.exist?(File.join(ROOT, "docs", _1)) })
    stale.concat(Dir[File.join(IMAGES, "*.png")].map { "reference/#{File.basename(_1)}" } - names)
  end

  private

  def check_coverage
    listed = YAML.load_file(CONTRACT).flat_map { |owner, methods| methods.keys.map { "#{owner}#{_1}" } }
    documented = entries.flat_map { _1.fetch("methods") }
    missing = listed - documented
    unknown = documented - listed
    repeated = documented.tally.select { |_name, count| count > 1 }.keys
    ids = entries.map { _1.fetch("id") } + @sections.map { _1.fetch("id") }
    problems = []
    problems << "no entry for #{missing.join(", ")}" if missing.any?
    problems << "not in test/contract/gamba.yml: #{unknown.join(", ")}" if unknown.any?
    problems << "in more than one entry: #{repeated.join(", ")}" if repeated.any?
    problems << "ids used twice: #{ids.tally.select { _2 > 1 }.keys.join(", ")}" if ids.uniq.size < ids.size
    unknown_anchors = entries.filter_map { _1["guide"] } - @guide_anchors
    problems << "no such anchor in docs/guide.html: #{unknown_anchors.join(", ")}" if unknown_anchors.any?
    raise ArgumentError, "script/reference.yml: #{problems.join("; ")}" if problems.any?
  end

  def entries
    @sections.flat_map { _1.fetch("entries") }
  end

  # Lines of HTML, each indented where it is written: a code block's own lines must keep theirs.
  def render_page
    [
      head,
      %(  <main id="main">),
      "    <header>",
      %(      <h1 class="page-title">Reference</h1>),
      %(      <p class="lede">Every public method of Gamba’s own API, with what it draws. Signatures and options are read from the code, and each example runs when the page is built; the <a href="guide.html#native">guide</a> tells how they fit together.</p>),
      %(      <ul class="toc">),
      *@sections.map { |section| %(        <li><a href="##{section.fetch("id")}">#{section.fetch("section")}</a></li>) },
      "      </ul>",
      "    </header>",
      *@sections.flat_map { section(_1) },
      "  </main>",
      "",
      foot
    ].join("\n") << "\n"
  end

  def section(section)
    id = section.fetch("id")
    [
      "",
      %(    <section id="#{id}" aria-labelledby="#{id}-title">),
      %(      <h2 id="#{id}-title">#{section.fetch("section")}</h2>),
      *section.fetch("entries").flat_map { entry(_1) },
      "    </section>"
    ]
  end

  def entry(entry)
    signatures = entry.fetch("methods").map { %(<code>#{CGI.escapeHTML(signature(_1))}</code>) }.join("<br>")
    guide = entry["guide"] && %( <a href="guide.html##{entry["guide"]}">More in the guide</a>.)
    [
      %(      <article id="#{entry.fetch("id")}" class="reference-entry">),
      %(        <h3 class="reference-signature">#{signatures}</h3>),
      %(        <p>#{entry.fetch("text").strip}#{guide}</p>),
      *(options(entry["options"]) if entry["options"]),
      *(example(entry) if entry["example"]),
      "      </article>"
    ]
  end

  def signature(name)
    owner_name, kind, method_name = name.match(METHOD).captures
    owner = Object.const_get(owner_name)
    method = (kind == ".") ? owner.method(method_name) : owner.instance_method(method_name)
    receiver = RECEIVERS.fetch(owner_name)
    parameters = method.parameters.map { |type, parameter| parameter_text(type, parameter) }
    return "#{receiver}.#{method_name.chomp("=")} = #{parameters.join}" if method_name.end_with?("=")

    "#{receiver}.#{method_name}#{"(#{parameters.join(", ")})" unless parameters.empty?}"
  end

  def parameter_text(type, name)
    case type
    when :req then name.to_s
    when :opt then "#{name} = …"
    when :rest then "*#{name}"
    when :keyreq then "#{name}:"
    when :key then "#{name}: …"
    when :keyrest then "**#{name}"
    when :block then "&#{name}"
    end
  end

  def options(options_by_label)
    rows = options_by_label.map do |label, constant|
      names = Object.const_get(constant).map { "<code>#{_1}</code>" }.join(" ")
      "          <dt>#{CGI.escapeHTML(label)}</dt><dd>#{names}</dd>"
    end
    [%(        <dl class="reference-options">), *rows, "        </dl>"]
  end

  def example(entry)
    code = entry.fetch("example")
    pdf = run(code, entry)
    block = %(<pre><code class="language-ruby">#{FORMATTER.format(Rouge::Lexers::Ruby.new.lex(code.chomp))}</code></pre>)
    return [block] unless pdf

    example = Example.new(entry.fetch("id"), code, pdf, entry.fetch("pages", 1))
    @examples << example
    width, height = page_size(pdf)
    images = example.image_names.each_with_index.map do |name, index|
      alt = (example.pages > 1) ? "Page #{index + 1} the example draws" : "What the example draws"
      %(<img src="#{name}" width="#{width}" height="#{height}" alt="#{alt}" loading="lazy">)
    end
    [
      %(        <div class="reference-example">),
      block,
      %(          <div class="reference-pages">#{images.join}</div>),
      "        </div>"
    ]
  end

  def page_size(pdf)
    reader = Gamba::PDF::Core::Reader.new(pdf)
    _reference, page = reader.pages.first
    left, bottom, right, top = reader.resolve(page[:MediaBox]).map { reader.resolve(_1) }
    [(right - left).round, (top - bottom).round]
  end

  # The bytes of the PDF the example draws, or nil when it draws none. With a page size, the example is a fragment run
  # on a native document of that size, `document` in its scope.
  def run(code, entry)
    # Examples that show what Helvetica lacks draw non-ASCII text in it on purpose.
    warning_hidden = Prawn::Fonts::AFM.hide_m17n_warning
    Prawn::Fonts::AFM.hide_m17n_warning = true
    in_directory do
      result = if (width, height = entry["page"])
        Gamba.document(page_size: [width, height], margin: EXAMPLE_MARGIN) { |document| fragment(document, code) }
      else
        Object.new.instance_eval { binding }.eval(code, ENTRIES)
      end
      result = result.to_s if result.is_a?(Gamba::Document)
      result if result.is_a?(String) && result.start_with?("%PDF")
    end
  rescue => exception
    raise exception.class, "script/reference.yml, #{entry.fetch("id")}: #{exception.message}", exception.backtrace
  ensure
    Prawn::Fonts::AFM.hide_m17n_warning = warning_hidden
  end

  def fragment(document, code)
    binding.eval(code, ENTRIES) # rubocop:disable Security/Eval -- our own examples, from script/reference.yml
  end

  def in_directory(&)
    raise ArgumentError, "corpus/cache is missing: run bundle exec rake corpus:fetch" unless File.directory?(DATA_DIRECTORY)

    Dir.mktmpdir do |directory|
      FILES.each { |name, path| FileUtils.ln_s(File.join(DATA_DIRECTORY, path), File.join(directory, name)) }
      Dir.chdir(directory, &)
    end
  end

  def draw(example)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "example.pdf")
      File.binwrite(path, example.pdf)
      example.image_names.each_with_index do |name, index|
        _output, error, status = Open3.capture3("mutool", "draw", "-q", "-r", RESOLUTION.to_s, "-o", File.join(ROOT, "docs", name), path, (index + 1).to_s)
        raise "mutool draw failed for #{name}: #{error}" unless status.success?
      end
    end
  end

  def head
    <<~HTML.chomp
      <!doctype html>
      <html lang="en">
      <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <title>Gamba Reference</title>
      <meta name="description" content="Every public method of Gamba’s own API, its signature and options read from the code, with an example and the page it draws.">
      <link rel="canonical" href="https://levups.github.io/gamba/reference.html">
      <meta property="og:title" content="Gamba Reference">
      <meta property="og:description" content="Every public method of Gamba’s own API, its signature and options read from the code, with an example and the page it draws.">
      <meta property="og:type" content="website">
      <meta property="og:url" content="https://levups.github.io/gamba/reference.html">
      <meta property="og:site_name" content="Level UP Solutions">
      <meta property="og:image" content="https://levups.github.io/gamba/og.png">
      <meta property="og:image:width" content="1200">
      <meta property="og:image:height" content="630">
      <meta property="og:image:alt" content="Gamba, Ruby gem: invoices, reports, labels: beautiful, accessible PDFs from Ruby. Your Prawn code runs as is.">
      <meta name="twitter:card" content="summary_large_image">
      <meta name="theme-color" content="#c2361b">
      <link rel="icon" href="favicon.svg" type="image/svg+xml">
      <link rel="preconnect" href="https://fonts.googleapis.com">
      <link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
      <link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Big+Shoulders+Display:wght@800&family=Inter+Tight:wght@400;600&family=Fira+Code&display=swap">
      <link rel="stylesheet" href="style.css">
      </head>
      <body>
      <!-- Written by script/reference_docs.rb from script/reference.yml: bundle exec rake docs:reference -->
      <a class="skip-link" href="#main">Skip to content</a>
      <div class="page">
        <nav class="site-nav" aria-label="Site">
          <a class="brand" href="./">Gamba</a>
          <a href="guide.html">Guide</a>
          <a href="reference.html" aria-current="page">Reference</a>
          <a href="migration.html">Migration</a>
          <a href="compatibility.html">Compatibility</a>
          <a href="benchmarks.html">Benchmarks</a>
          <a href="https://github.com/levups/gamba">GitHub</a>
        </nav>
    HTML
  end

  def foot
    <<~HTML.chomp
        <footer class="family">
          <p>Gems by <a href="https://github.com/levups">Level UP Solutions</a></p>
          <nav aria-label="Level UP Solutions gems">
            <ul>
              <li><a href="https://levups.github.io/super-slim/">SuperSlim</a></li>
              <li><a href="https://levups.github.io/agentry/">Agentry</a></li>
              <li><a href="https://levups.github.io/gamba/" aria-current="page">Gamba</a></li>
              <li><a href="https://levups.github.io/crumbly/">Crumbly</a></li>
              <li><a href="https://levups.github.io/maptain/">Maptain</a></li>
            </ul>
          </nav>
          <p><a href="https://github.com/levups/gamba">Source on GitHub</a></p>
        </footer>
      </div>
      <script src="site.js"></script>
      </body>
      </html>
    HTML
  end
end

if $PROGRAM_NAME == __FILE__
  reference = ReferenceDocs.new
  if ARGV.include?("--check")
    stale = reference.stale
    abort "Out of date in docs/: #{stale.join(", ")}. Run bundle exec rake docs:reference" if stale.any?
  else
    reference.write
    puts "Wrote docs/reference.html and #{reference.examples.sum(&:pages)} images"
  end
end
