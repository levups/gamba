# Gamba

Gamba is a Ruby library that writes PDF files: invoices, reports, labels, anything you can lay out as text, tables,
images and shapes. You describe the layout, stacks, rows, tables, headers and footers, and Gamba measures it, places
it, breaks pages where a reader expects them, and tags the result for screen readers.

It also runs code written for [Prawn](https://github.com/prawnpdf/prawn) 2.5, the most widely used PDF library for
Ruby, and for its companions prawn-table and prawn-svg, unchanged and down to the pixel: a one-page invoice renders
about four times faster and the file is a quarter lighter (see [Performance](#performance)). An application moves
from one API to the other one block at a time ([the migration guide](https://levups.github.io/gamba/migration.html)).

Website and guide: https://levups.github.io/gamba/. Every method of Gamba's own API, with its options and the page an
example of it draws: [the reference](https://levups.github.io/gamba/reference.html).

Coding agents can start from <https://levups.github.io/gamba/llms.txt>, or read this README and the
website's pages as one Markdown file: <https://levups.github.io/gamba/llms-full.txt>.

## Installation

Gamba needs Ruby 3.3 or later. In your Gemfile:

```ruby
gem "gamba"
```

`require "gamba"` loads Gamba alone, under its own names: `Gamba.document`, and Prawn's API as `Gamba::Prawn`. It
defines no `Prawn` constant, so it loads next to the prawn gem.

To run code written for Prawn, replace `prawn`, `prawn-table` and `prawn-svg` in your Gemfile with one line that
loads Gamba under Prawn's names:

```ruby
gem "gamba", require: "gamba/prawn"
```

Outside Bundler, `require "gamba/prawn"` in place of `require "prawn"`, `require "prawn/table"` and
`require "prawn-svg"`, and `require "gamba/measurement_extensions"` in place of `require "prawn/measurement_extensions"`.
`pdf.table` and `pdf.svg` need nothing more. `gamba/prawn` refuses to load next to the prawn gem.

The gem ships RBS signatures in `sig/` for Prawn's API and Gamba's own, so editors and type checkers know each method
and its parameters; nothing of them loads with `require "gamba"`.

## A first document

```ruby
require "gamba"

Gamba.document do |document|
  document.footer { |footer, page| footer.text "Page #{page.number} of #{page.total}" }
  document.text "Hello, World!", role: :h1
  document.table([{sku: "A-1", quantity: 2}], columns: {sku: {title: "SKU"}, quantity: {title: "Qty"}})
end.write("hello.pdf")
```

This writes `hello.pdf` with a heading, which also makes the PDF's first bookmark, a two-row table and a footer
numbering the pages. The same document with Prawn's API, which Gamba runs as it is:

```ruby
require "gamba/prawn"

Prawn::Document.generate("hello.pdf") do
  text "Hello, World!"
  table [%w[SKU Qty], %w[A-1 2]]
end
```

Everything else Prawn documents works the same way: fonts, colors, images, columns, page numbers, links,
encryption. Prawn's manual applies as it is, and [the guide](https://levups.github.io/gamba/guide.html) covers what
Gamba adds.

With `gamba/prawn`, the constant is still `Prawn`, so you don't have to rename anything. `Prawn::VERSION` reports `2.5.0`, the
version of the API Gamba reproduces, for code that checks it. Gamba's own version is `Gamba::VERSION`.

## What Gamba adds

Anything that would change how a page looks compared with Prawn is off until you ask for it.

An API of its own, next to Prawn's. The block receives the document instead of running inside it, options are
keywords, and a mistyped one raises, naming the closest option, instead of being ignored:

```ruby
document = Gamba.document(page_size: "A4", lang: "en") do |document|
  document.style :title, size: 18, weight: :bold
  document.text "Invoice INV-2026-0001", style: :title
  document.draw InvoiceLines.new(invoice) # any object with call(document)
end
document.write("invoice.pdf")
```

Layout is described instead of computed: a `stack` puts boxes one under the other and breaks pages between them, a
`row` puts them side by side, and each is measured before anything is drawn.

```ruby
document.row(gap: 24, padding: 12, background: "f5f5f5") do |row|
  row.stack(gap: 4) { |stack| stack.text "Alice Martin", style: :title; stack.text "1 Example Street" }
  row.text "Due on 1 December 2026", width: 150, align: :right
end
```

`Gamba.document(debug: true)` draws the margins, the outline of every box and the baseline of every line over each
page, to see why a layout came out as it did; it moves nothing.

Code written for Prawn adopts it one block at a time, `gamba { |document| document.text "Total", style: :title }`,
and `document.prawn` gives a native document all of Prawn's API. A header and a footer are declared once, and know
their page:

```ruby
document.footer(gap: 12) { |footer, page| footer.text "Page #{page.number} of #{page.total}", align: :center }
```

Tables have named columns, and rows that are hashes or objects, so nothing is counted by position:

```ruby
document.table(lines, columns: {sku: {title: "SKU", width: 60}, description: {}, total: {align: :right, weight: :bold}})
```

Pages break where a reader expects them: a paragraph leaves no single line at the bottom or the top of a page
(`widows` and `orphans`, 2 unless told), a heading with `keep_with_next: true` moves with what follows it, and a
stack with `header: true` draws its first box again at the top of each page it goes on to.

Text, styles, components, stacks, rows, grids, tables, images, SVGs, codes, headers, footers, these page breaks,
semantic roles and signatures are there today; forms and complex scripts come next
([the plan](https://github.com/levups/gamba/issues/69)).

Ligatures, kerning, tabular figures and small capitals from OpenType fonts, per font:

```ruby
font "Inter.ttf", features: %i[liga kern tnum smcp]
```

A variable font embeds as the static font of the position asked, by its axes or by the name of an instance:

```ruby
font "InterVariable.ttf", variations: {wght: 650}
document.register_font "Inter", normal: "InterVariable.ttf", bold: {file: "InterVariable.ttf", instance: "Bold"}
```

Characters a font lacks, such as Greek in a Latin font, come from the families named by `fallback_fonts:` or
`document.fallback_fonts`, and web fonts in WOFF load like the TrueType or OpenType font they hold:

```ruby
Gamba.document(fallback_fonts: ["DejaVu"]) { |document| document.register_font "DejaVu", normal: "DejaVuSans.woff" }
```

Hyphenation, with TeX's patterns for English, French, German, Spanish, Italian and Dutch: per call in Prawn's API,
and in Gamba's for every text and table cell whose language, its `lang`, its container's, the `:default` style's
or the document's, has patterns (`hyphenate: false` keeps a text's words whole, `cell: {hyphenate: false}` a
table's):

```ruby
text "Typographers have long known that hyphenation evens the spacing of justified paragraphs.", align: :justify, hyphenate: "en"
```

PDF/A-3b archival files, and Factur-X electronic invoices (the French and German standard that embeds the invoice
data as XML inside the PDF). Gamba writes the XML of every profile, from minimum to extended, from a `Gamba::Invoice`,
which computes the totals and the VAT breakdown with EN 16931's rounding, in exact decimals; or it embeds the XML your
invoicing system produced. `Gamba::Invoice.from_xml` reads such XML back.

```ruby
invoice = Gamba::Invoice.new(number: "INV-2026-0001", issued_on: Date.new(2026, 11, 12), due_on: Date.new(2026, 12, 12),
  seller: {name: "Example SAS", vat: "FR32123456789", address: {lines: "1 Example Street", postcode: "75001", city: "Paris", country: "FR"}},
  buyer: {name: "Alice Martin", address: {lines: "2 Example Avenue", postcode: "69001", city: "Lyon", country: "FR"}},
  lines: [{name: "Post", quantity: 2, unit_price: "50.00", vat_rate: 20}])
invoice.due # => (120/1)

Prawn::Document.new(pdf_a: true, info: {Title: "Invoice INV-2026-0001"}) do
  font "Inter.ttf" # PDF/A needs embedded fonts: the 14 standard ones raise, and so does encryption
  # ...
  factur_x invoice # or File.read("factur-x.xml"), profile: :basic (minimum, basic_wl, basic, en16931, extended)
end
```

The invoice is checked against the EN 16931 business rules first, and with `factur_x invoice, rules: :fr` against those
of France's e-invoicing reform too; `Gamba::Invoice::RuleViolation` names each rule broken, such as
`BR-CO-25: an invoice with an amount due needs due_on or payment_terms`.

Tagged PDF for screen readers: `pdf: :ua` (PDF/UA-1) and `pdf_a: :a` (PDF/A-3a) tag the boxes of Gamba's own API
from their roles (a list item's bullet or number is its `role: :list_label`, and `numbering: :decimal` says how a
`role: :list` counts), and raise where a rule is broken (a figure without `alt`, a list item outside a list; under `pdf: :ua`
also no `lang`, no title, a skipped heading level).

```ruby
Gamba.document(pdf: :ua, lang: "en", info: {Title: "Quarterly report"}) do |document|
  document.register_font "Inter", normal: "Inter.ttf"
  document.style :default, font: "Inter"
  document.text "Quarterly report", role: :h1
  document.image "chart.png", alt: "Sales by month, 2026"
end
```

Merging existing PDFs, such as carrier labels or supplier invoices, one page after another. This replaces the
combine_pdf gem for that use:

```ruby
Gamba.combine([label, other_label], page_size: [288, 432], orientation: :portrait)
Gamba.combine([cover, {pdf: report, pages: 2..5, rotate: 90, outline: "Report"}])
Gamba.split(report, every: 1) # one PDF per page; Gamba.page_count(report) counts them
```

Drawing on a page of an existing PDF, such as a letterhead or a pre-printed form, under every page or anywhere at
any size. It is written once, however many pages use it:

```ruby
Prawn::Document.new(background_pdf: "letterhead.pdf") do
  pdf_page "terms.pdf", page: 2, width: 200
end
```

A watermark across every page, beneath its content, along the page's diagonal unless told otherwise. It is written
once per page size, and tagged documents mark it as an artifact:

```ruby
Prawn::Document.new(watermark: {text: "Courtesy translation", opacity: 0.2})
```

Form fields a reader fills in: text, check boxes, radio buttons and choices, each drawn by an appearance of its own,
so every viewer shows it the same way, and named by its `tooltip` for screen readers, which tagged documents let
read each field where it stands:

```ruby
text_field "name", at: [0, 700], width: 200, height: 20, value: "Alice Martin"
check_box "terms", at: [0, 670], checked: true, tooltip: "I accept the terms of sale"
Gamba.fill(order_form, "name" => "Alice Martin", flatten: true) # an existing form, filled then flattened
```

PAdES signatures over the whole file, which Acrobat and Poppler verify, timestamped by the authority you name, with a
key from OpenSSL or one kept in an HSM:

```ruby
document.sign(certificate:, key:, reason: "Approval", location: "Paris")
document.sign(certificate:, signer: ->(digest) { hsm.sign(digest) }, timestamp: "https://tsa.example.com")
Gamba.sign(contract_pdf, certificate:, key:) # an existing PDF, its bytes and signatures kept
Gamba.sign(payslip_pdf, certificate:, key:, password: "owner", appearance: {at: [360, 140]}) # encrypted, visible
```

Print-ready files: spot colours, a brand's ink at any tint, a bleed with crop marks around the trimmed page, the
press's ICC profile as output intent, and images that keep their own ICC profile:

```ruby
Prawn::Document.new(page_size: [255, 156], bleed: 9, crop_marks: true, output_intent: "PSOcoated_v3.icc",
                    image_profiles: true) do
  fill_color spot_color("PANTONE 185 C", cmyk: [0, 91, 76, 0], tint: 0.4)
end
```

QR codes, DataMatrix and barcodes (Code 128, EAN-13, EAN-8, Code 39, ITF-14) in pure Ruby, drawn as vectors: one
fill per code, read back by zbar and libdmtx in CI:

```ruby
qr_code "https://example.com/pay/INV-2026-0001", at: [400, 700], size: 80, level: :m
barcode "0123456789012", type: :ean13, width: 120, height: 40, text: true
data_matrix "alice@example.com", size: 40
```

Rails, 8.0 and later, with nothing to configure: controllers render PDFs, `.pdf.rb` templates draw them with the
view's helpers and translations, and Gamba loads before the server forks when the application eager loads:

```ruby
render pdf: InvoiceDocument.new(@invoice), filename: "invoice.pdf" # anything answering to_pdf, or a document
```

Outside Rails, loading font and SVG support once, before a server such as Puma or Unicorn forks its workers, so they
share it in memory:

```ruby
Gamba.eager_load!
```

### More on combining PDFs

`Gamba.combine` takes the bytes of each PDF and returns the bytes of the merged one. It reads the cross-reference
formats PDF writers use, including incremental updates, and files encrypted with an owner password only (RC4,
AES-128 and AES-256). A file that needs a password to open raises `Prawn::Errors::EncryptedPDF`, and a damaged one
it cannot repair raises `Prawn::Errors::MalformedPDF`. A file without pages adds none; when no source has a page,
`Gamba.combine`, `Gamba.fill` and `Gamba.split` raise `Prawn::Errors::MalformedPDF`, and when the pages chosen leave
none, `Gamba.combine` raises `ArgumentError`, since a PDF needs one.

Pages are copied as they were encoded, and resources several files share, like a carrier's fonts and logo, are
written once. With `page_size`, each page is scaled from its lower left corner to fit, keeping its proportions.
With `orientation`, a page the other way round turns a quarter counterclockwise, as combine_pdf does. A page's
`/Rotate` is applied to its content, where combine_pdf left it to the viewer.

A source given as a Hash takes `pages:` (a Range, an Array or an Integer, from 1, in the order given), `rotate:` (a
quarter turn clockwise, or two, or three) and `outline:`, a title its bookmarks go under. Bookmarks are carried over,
and links and bookmarks land on the copies of their pages, named destinations included; a bookmark to a page left out
goes. Form fields on the pages copied come along, a field named like one of an earlier source renamed `name_2`,
`name_3`… so both keep their values. Tagged sources keep their structure, under one root in order, so the merged
file stays tagged; what sat on pages left out goes. When every source is PDF/UA and given whole, all its pages once
and in order, so is the merged file, titled as the first source; pages picked or split stay tagged but claim nothing.

## Files your users send

Applications often put user content into PDFs: an uploaded logo, a font, a name typed in a form, a PDF to attach.
Any of it can be built to attack the server that renders it.

- SVG images fetch nothing from the web unless you pass `enable_web_requests: true`. prawn-svg 0.40 fetched by
  default, so a submitted SVG could make your server request any URL. prawn-svg 1.0 plans the same default as
  Gamba.
- An SVG reads only what you allow. Base64 `data:` URLs of PNG, JPEG and SVG images always load; `http` and
  `https` URLs need `enable_web_requests: true`; files need `enable_file_requests_with_root`, and only regular
  files inside that directory load, symbolic links in it followed. Any other URL, path or scheme is skipped with a
  warning, and an entity the SVG declares from a file or URL is never read.
- An SVG can't make Gamba loop or run out of stack through references (`<use>`, `<tref>`, gradients) or deep
  nesting. An SVG it loads with `<use>` or `<image>` is checked the same way, SVG images stop 16 levels inside
  one another, and they draw within the budget of the SVG that embeds them.
- Fonts an SVG declares with `@font-face` disappear once it is drawn, and one that is not a font is left out. In
  prawn-svg, an uploaded SVG declaring a "Helvetica" font changed the font of the application's own text.
- A damaged or malicious PNG, JPEG, TrueType, OpenType, WOFF or PDF file either renders or raises an error Gamba
  names (`Prawn::Errors::UnsupportedImageType`, `Prawn::Images::JPG::FormatError`, `Gamba::TrueType::Error`,
  `Prawn::Errors::MalformedPDF`, or `Prawn::Errors::CannotFit` when a damaged font makes a glyph wider than the
  page). A PNG inflates no further than the size its header gives. A WOFF font unpacks to 64 MB at most, each table
  no further than the length it declares, and a WOFF 2 font, read with the optional `brotli` gem, no further than
  100 times its own size. CI corrupts sample files on every run to check this.
- `Gamba.combine` and `pdf_page` stop at 64 levels of nested arrays and dictionaries and at 256 MB of decompressed data, and
  ignores references that lead back to themselves, so a crafted PDF can't send it into a loop or fill
  memory.
- Text with inline formatting (`inline_format: true`) is parsed in linear time, whatever the markup.
- The `/ID` of an encrypted PDF mixes in a secret, its passwords or a random one under AES-256, so it reveals
  nothing about the content to someone without them.

Inline formatting still turns `<link href="...">` into a clickable link. Escape user text before you put it inside
markup with `Gamba.escape_markup`: `h` and Rails' `tag` helpers also encode `'` and `"`, which the markup draws as
typed. It escapes text, not an attribute's value: give a link from user data as a span's `link:`. Gamba's own API
needs no escaping at all: a text and a table cell take spans, an array of pieces, each a String or a Hash of its
`text:` and the style it changes (`weight:`, `color:`, `link:`…), never read as markup. A word with no space to
break at, thousands of characters long, takes time that grows with the square of its length, as in Prawn: limit the
length of what users type.

To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Checking your app's PDFs

Tests that check a PDF's bytes break on every harmless change. Gamba's own checks, those its oracle compares it with
Prawn by, come as assertions for Minitest and matchers for RSpec, loaded only on request. They need `mutool`, and
`pdftoppm` and `qpdf` for pages and validity; a missing tool fails with its install command, or skips the check
with `Gamba::Testing.missing_tools = :skip`.

```ruby
require "gamba/minitest" # in test_helper.rb

assert_pdf_text pdf, "Invoice INV-2026-0001", page: 1 # bytes or a path; a Regexp works too
assert_same_pages expected_pdf, pdf                   # text, positions and pixels in MuPDF and Poppler
assert_valid_pdf pdf                                  # qpdf and Poppler
assert_pdf_a pdf                                      # veraPDF
```

```ruby
require "gamba/rspec" # in spec_helper.rb

expect(pdf).to have_pdf_text("Invoice INV-2026-0001", page: 1)
expect(pdf).to have_same_pages_as(expected_pdf)
expect(pdf).to be_a_valid_pdf
```

Before switching, you can compare what your app produces under both libraries. `script/capture_pdfs.rb` saves
every PDF your test suite renders, named after the test. Run the suite once with Prawn and once with Gamba, then
compare the two directories with the same checks:

```sh
GAMBA_CAPTURE_DIRECTORY=tmp/prawn RUBYOPT=-r/path/to/gamba/script/capture_pdfs.rb bin/rails test
GAMBA_CAPTURE_DIRECTORY=tmp/gamba RUBYOPT=-r/path/to/gamba/script/capture_pdfs.rb bin/rails test
ruby /path/to/gamba/script/capture_pdfs.rb tmp/prawn tmp/gamba
```

## Performance

`bundle exec rake bench` renders each document in `bench/documents` with Prawn 2.5 and with Gamba, in 7 fresh
YJIT processes each, taking turns. Each process times 20 renders, and the table shows the median of the 7, on
Ruby 4.0.9:

| Document | Prawn | Gamba | Allocations, Prawn → Gamba | Weight, Prawn → Gamba |
|---|---:|---:|---:|---:|
| Invoice, one page | 22.5 ms | 5.2 ms | 163,879 → 26,718 | 38,766 → 28,990 bytes |
| Report, 101 pages | 529.0 ms | 152.8 ms | 3,350,867 → 766,398 | 207,815 → 164,923 bytes |
| Catalog, 1,000 table rows | 545.7 ms | 242.2 ms | 3,979,956 → 1,717,915 | 147,731 → 134,085 bytes |

Files are lighter because Gamba compresses streams and packs objects together, which PDF 1.5 allows and Prawn
doesn't do. The same documents written with Gamba's own API are measured untagged and tagged for PDF/UA: tagging
costs 8 to 21% more allocations and 8 to 65% in weight, the catalog's structure tree holding each of its cells.
Charts and peak memory are on the [benchmarks page](https://levups.github.io/gamba/benchmarks.html).

## How we know the pages are the same

The test suite renders every example of Prawn's and prawn-table's manuals, and every sample SVG of prawn-svg, once
with the original gems and once with Gamba. For each pair it compares the text and its position to 0.01 pt, the
pixels at 150 dpi in two unrelated renderers (MuPDF and Poppler), whether `qpdf --check` accepts the file, and its
size. We call this the oracle.

Gamba does not copy Prawn's bugs. When Prawn crashes, writes an invalid PDF or contradicts its own documentation,
Gamba fixes it, and the [compatibility page](https://levups.github.io/gamba/compatibility.html) lists each fix with
its proof.

## Development

Prawn runs from its own bundle, `oracle/Gemfile`, so the oracle can compare the two. The tests need `mutool`,
`pdftoppm`, `qpdf`, `zbarimg` and `dmtxread` (`brew install mupdf-tools poppler qpdf zbar dmtx-utils`), and Prawn's
manual and sample data, which `rake corpus:fetch` downloads into `corpus/cache`. Without that cache, the comparison tests are skipped.

```sh
bundle install && BUNDLE_GEMFILE=oracle/Gemfile bundle install
bundle exec rake corpus:fetch
bundle exec rake test
bundle exec rubocop
```

Other commands:

```sh
ORACLE_CANDIDATE=prawn bundle exec rake test                     # Prawn against itself, to check the oracle
FUZZ_SEED=42 FUZZ_CASES=500 bundle exec ruby -Itest test/fuzz_test.rb  # random documents, compared with Prawn
INPUT_FUZZ_SEED=42 INPUT_FUZZ_CASES=400 bundle exec ruby -Itest test/input_fuzz_test.rb  # corrupted images and fonts
bundle exec rake bench                                           # writes docs/benchmarks.json
bundle exec rake bench:combine                                   # Gamba.combine on 500 labels, without JIT and with YJIT
bundle exec rake docs:reference                                  # writes docs/reference.html and its images
```

`ruby -Itest script/fuzz_minimize.rb tmp/fuzz/documents/fuzz_0042.rb` shrinks a failing fuzz document. PDF/A
files are also checked by veraPDF when it is installed (`brew install verapdf`).

The files that define what "compatible" means:

- `test/oracle_passing.txt`: examples that must stay identical to Prawn's. One that becomes identical joins it.
- `test/divergences.yml`: Prawn bugs Gamba fixes, with the specification that proves each one and the exact
  differences the oracle must find.
- `test/oracle_examples`: documents of our own, for cases the manuals don't show.
- `test/contract/prawn-2.5.0.yml`: Prawn's public methods, generated by `script/contract_extract.rb`. Every call
  Prawn accepts must keep working; exceptions are settled in `test/contract/decisions.yml`.

See [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.

### Releasing

Pull requests leave `CHANGELOG.md` alone. A release starts by writing its notes under `## [Unreleased]`, from the
pull requests merged since the last tag, without committing them. Then, from an up-to-date `main` with green CI:

```sh
bin/release minor --dry-run   # shows the notes and the changes, writes nothing
bin/release minor             # or patch, major, or an exact version such as 1.2.0
```

`main` takes no direct push, so `bin/release` dates the notes and bumps the version on a `release/vX.Y.Z` branch,
opens a pull request that merges itself once CI is green, and waits for it (`bin/release --wait X.Y.Z` if you
stopped it). The merge starts the Release workflow, which waits for a maintainer's approval, tags the merge commit
`vX.Y.Z`, publishes the gem to RubyGems through trusted publishing and creates the GitHub release with the notes
and the `.gem`.

## License

By Level UP Solutions. Gamba is derived from Prawn, PDF::Core, TTFunk and prawn-table, by Gregory Brown and their
contributors, and is licensed like them: under Matz's original terms for Ruby, or the GPLv2, or the GPLv3. Its SVG
support comes from prawn-svg, by Roger Nesbitt, under the MIT license. See `LICENSE`.
