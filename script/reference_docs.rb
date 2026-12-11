# frozen_string_literal: true

# Writes docs/reference.html from script/reference.yml and the code, and the PNG each example draws, named after a
# digest of what its pages reach: a change that moves what an example draws renames its image. --check writes nothing
# and exits 1 if the page or an image is out of date. Needs corpus/cache and mutool.

require "cgi"
require "digest"
require "fileutils"
require "gamba/pdf_check"
require "gamba/prawn"
require "tmpdir"
require "yaml"

class ReferenceDocs
  ROOT = File.expand_path("..", __dir__)
  PAGE = File.join(ROOT, "docs/reference.html")
  IMAGES = File.join(ROOT, "docs/reference")
  ENTRIES = File.join(__dir__, "reference.yml")
  CONTRACT = File.join(ROOT, "test/contract/gamba.yml")
  GUIDE = File.join(ROOT, "docs/guide.html")
  SITE_SCRIPT = File.join(ROOT, "docs/site.js")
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
  DESCRIPTION = "Every public method of Gamba’s own API, its signature and options read from the code, with an example and the page it draws."

  # Keys an annotation reaches its page by, and the encoding of a stream, which depends on the zlib Ruby is built with:
  # left out of the digest. A page's /Parent is too, a field's is not.
  DIGEST_SKIPPED_KEYS = %i[P Length Filter].freeze
  # What MuPDF draws from outside the pages: form fields' defaults and appearances, and optional content.
  DIGESTED_CATALOG_KEYS = %i[AcroForm OCProperties].freeze
  TYPE_PAGE = Gamba::PDF::Core::Name.new(value: "Page")

  Example = Struct.new(:id, :code, :pdf, :pages) do
    def digest
      @digest ||= begin
        # The resolution too: drawn at another, every image gets a new name and is drawn again.
        digest = Digest::SHA256.new << "#{RESOLUTION} " << code.b
        visited = {}
        reader.pages.first(pages).each { |_reference, page| feed(digest, page, visited) }
        catalog = reader.catalog
        DIGESTED_CATALOG_KEYS.each { |key| feed(digest, {key => catalog[key]}, visited) }
        digest.hexdigest[0, 10]
      end
    end

    def image_names
      @image_names ||= (1..pages).map { |page| "reference/#{id}-#{digest}#{"-#{page}" if pages > 1}.png" }
    end

    # Each page's size as mutool draws it: its crop box, turned by its /Rotate.
    def sizes
      reader.pages.first(pages).map do |_reference, page|
        left, bottom, right, top = reader.resolve(page[:CropBox] || page[:MediaBox]).map { reader.resolve(_1).to_f }
        width, height = (right - left).abs.round, (top - bottom).abs.round
        (reader.resolve(page[:Rotate]).to_i % 180 == 90) ? [height, width] : [width, height]
      end
    end

    def page_count
      reader.pages.size
    end

    private

    def reader
      @reader ||= Gamba::PDF::Core::Reader.new(pdf)
    end

    def feed(digest, value, visited)
      if value.is_a?(Gamba::PDF::Core::Reader::Ref)
        # A reference is written as the order its object was first reached in, followed by the object the first time
        # only: swapping two references, or an object for a reference, changes the digest.
        return digest << "R#{visited[value.number]} " if visited.key?(value.number)

        digest << "R#{visited[value.number] = visited.size}= "
        value = reader.resolve(value)
      end
      case value
      when Hash
        digest << "<<"
        value.each do |key, item|
          next if DIGEST_SKIPPED_KEYS.include?(key) || (key == :Parent && value[:Type] == TYPE_PAGE)

          digest << "/#{key} "
          feed(digest, item, visited)
        end
        digest << ">>"
      when Array
        digest << "["
        value.each { feed(digest, _1, visited) }
        digest << "]"
      when Gamba::PDF::Core::Reader::Stream
        feed(digest, value.dictionary, visited)
        bytes = stream_bytes(value)
        digest << "stream #{bytes.bytesize} " << bytes
      when Gamba::PDF::Core::Name
        digest << "/#{value.value} ".b
      when Gamba::PDF::Core::Real
        digest << "#{value.source} ".b
      else
        digest << "#{value.inspect} ".b
      end
    end

    # A JPEG is embedded as it is: only Flate is decoded, without the reader's limit on what a hostile file inflates
    # to, which a plain image can pass: the examples are ours.
    def stream_bytes(stream)
      flate = Array(reader.resolve(stream.dictionary[:Filter])) == [Gamba::PDF::Core::Reader::FLATE]
      flate ? Zlib::Inflate.inflate(stream.data) : stream.data
    end
  end

  def initialize
    @sections = YAML.load_file(ENTRIES)
    @guide_anchors = File.read(GUIDE, encoding: Encoding::UTF_8).scan(/ id="([^"]+)"/).flatten
    @lines_by_file = Hash.new { |lines, file| lines[file] = File.readlines(file, encoding: Encoding::UTF_8) }
    @examples = []
  end

  def html
    @html ||= begin
      found = problems
      raise ArgumentError, found.join("\n") if found.any?

      render_page
    end
  end

  def examples
    html
    @examples
  end

  def write
    File.write(PAGE, html)
    FileUtils.mkdir_p(IMAGES)
    examples.each { |example| draw(example) unless example.image_names.all? { File.exist?(docs_path(_1)) } }
    orphan_images.each { File.delete(docs_path(_1)) }
  end

  # What is out of date, relative to docs/.
  def stale
    stale = []
    stale << "reference.html" unless File.exist?(PAGE) && File.read(PAGE, encoding: Encoding::UTF_8) == html
    stale + missing_images + orphan_images
  end

  # Read without running any example.
  def problems
    listed = YAML.load_file(CONTRACT).flat_map { |owner, methods| methods.keys.map { "#{owner}#{_1}" } }
    documented = entries.flat_map { _1.fetch("methods") }
    missing = listed - documented
    unknown = documented - listed
    repeated = documented.tally.select { |_name, count| count > 1 }.keys
    ids = (entries + @sections).map { _1.fetch("id") }
    repeated_ids = ids.tally.select { |_id, count| count > 1 }.keys
    # site.js fills the elements with these ids on whichever page has them.
    reserved_ids = ids & ["main", *@sections.map { "#{_1.fetch("id")}-title" }, *File.read(SITE_SCRIPT, encoding: Encoding::UTF_8).scan(/getElementById\("([^"]+)"\)/).flatten]
    unnamed_receivers = listed.filter_map { _1[/\A(.+?)#/, 1] }.uniq - RECEIVERS.keys
    unknown_anchors = entries.filter_map { _1["guide"] } - @guide_anchors
    problems = []
    if missing.any?
      problems << "no entry for #{missing.join(", ")}: add one to a section of script/reference.yml, with an id, its methods " \
        "and a text, an example with its page size and alt text if it draws, then run bundle exec rake docs:reference"
    end
    problems << "not in test/contract/gamba.yml: #{unknown.join(", ")}" if unknown.any?
    problems << "in more than one entry: #{repeated.join(", ")}" if repeated.any?
    problems << "ids used twice: #{repeated_ids.join(", ")}" if repeated_ids.any?
    problems << "ids the page or docs/site.js already use: #{reserved_ids.join(", ")}" if reserved_ids.any?
    problems << "no such anchor in docs/guide.html: #{unknown_anchors.join(", ")}" if unknown_anchors.any?
    problems << "no variable name for #{unnamed_receivers.join(", ")}: add one to ReferenceDocs::RECEIVERS" if unnamed_receivers.any?
    entries.each do |entry|
      id = entry["id"]
      takes_block = (entry.fetch("methods") - unknown).any? { block?(_1) }
      problems << "#{id} takes a block: give its parameters, block: \"|stack|\"" if takes_block && !entry["block"]
      problems << "#{id} takes no block: remove block:" if entry["block"] && !takes_block
      entry.fetch("options", {}).each_value { problems << "#{id}: no constant #{_1}" unless Object.const_defined?(_1) }
      if entry["example"] && Array(entry["alt"]).size != entry.fetch("pages", 1)
        problems << "#{id} draws: give alt: what a reader sees, one per page"
      end
    end
    problems.map { "script/reference.yml: #{_1}" }
  end

  private

  def image_names
    examples.flat_map(&:image_names)
  end

  def missing_images
    image_names.reject { File.exist?(docs_path(_1)) }
  end

  def orphan_images
    Dir[File.join(IMAGES, "*.png")].map { "reference/#{File.basename(_1)}" } - image_names
  end

  def docs_path(name)
    File.join(ROOT, "docs", name)
  end

  def method_object(name)
    owner_name, kind, method_name = name.match(METHOD).captures
    owner = Object.const_get(owner_name)
    (kind == ".") ? owner.method(method_name) : owner.instance_method(method_name)
  end

  # A method takes a block when it names one, or its body yields or asks block_given?.
  def block?(name)
    method = method_object(name)
    return true if method.parameters.any? { |type, _name| type == :block }

    file, line = method.source_location
    return false unless file

    lines = @lines_by_file[file]
    definition = lines[line - 1]
    # An attribute, or an endless method, is its line.
    one_line = !definition.match?(/\A\s*def\s/) || definition.match?(/\bdef\s+[\w.]+[?!]?(\(.*\))?\s*=\s/)
    indent = definition[/\A */]
    body = one_line ? [] : lines[line..].take_while { !_1.start_with?("#{indent}end") }
    [definition, *body].join.match?(/\byield\b|\bblock_given\?/)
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
    signatures = entry.fetch("methods").map { %(<code>#{CGI.escapeHTML(signature(_1, entry["block"]))}</code>) }.join("<br>")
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

  # A class method on its constant, an instance method on a variable named after its class.
  def signature(name, block_parameters)
    owner_name, kind, method_name = name.match(METHOD).captures
    receiver = (kind == ".") ? owner_name : RECEIVERS.fetch(owner_name)
    parameters = method_object(name).parameters.filter_map { |type, parameter| parameter_text(type, parameter) }
    return "#{receiver}.#{method_name.chomp("=")} = #{parameters.join}" if method_name.end_with?("=")
    # A constructor is called as Owner.new.
    receiver, method_name = owner_name, "new" if method_name == "initialize"

    block = " { #{block_parameters} … }" if block?(name)
    "#{receiver}.#{method_name}#{"(#{parameters.join(", ")})" unless parameters.empty?}#{block}"
  end

  def parameter_text(type, name)
    case type
    when :req then name.to_s
    when :opt then "#{name} = …"
    when :rest then "*#{name}"
    when :keyreq then "#{name}:"
    when :key then "#{name}: …"
    when :keyrest then "**#{name}"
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
    example = Example.new(entry.fetch("id"), code, run(code, entry), entry.fetch("pages", 1))
    raise ArgumentError, "its example draws #{example.page_count} pages, give pages: #{example.page_count}" unless example.page_count == example.pages

    images = example.image_names.zip(example.sizes).each_with_index.map do |(name, (width, height)), index|
      alt = Array(entry["alt"])[index]
      text = (example.pages > 1) ? "Page #{index + 1} of #{example.pages}: #{alt}" : alt
      %(<img src="#{name}" width="#{width}" height="#{height}" alt="#{CGI.escapeHTML(text)}" loading="lazy">)
    end
    @examples << example
    [
      %(        <div class="reference-example">),
      %(<pre><code class="language-ruby">#{highlight(code.chomp)}</code></pre>),
      %(          <div class="reference-pages">#{images.join}</div>),
      "        </div>"
    ]
  rescue => exception
    raise ArgumentError, "script/reference.yml, #{entry.fetch("id")}: #{exception.message}", exception.backtrace
  end

  # Rouge, as docs:highlight writes it, is in the Gemfile's development group only: loaded here, not with the file.
  def highlight(code)
    require "rouge"
    Rouge::Formatters::HTML.new.format(Rouge::Lexers::Ruby.new.lex(code))
  end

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
      raise ArgumentError, "its example returns no PDF: end it with the document, or its render" unless result.is_a?(String) && result.start_with?("%PDF")

      result
    end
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
      Gamba::PdfCheck.with_path(example.pdf) do |path|
        Gamba::PdfCheck.mutool("draw", "-r", RESOLUTION.to_s, "-o", File.join(directory, "%d.png"), path)
      end
      example.image_names.each_with_index { |name, index| FileUtils.mv(File.join(directory, "#{index + 1}.png"), docs_path(name)) }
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
      <meta name="description" content="#{DESCRIPTION}">
      <link rel="canonical" href="https://levups.github.io/gamba/reference.html">
      <meta property="og:title" content="Gamba Reference">
      <meta property="og:description" content="#{DESCRIPTION}">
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
