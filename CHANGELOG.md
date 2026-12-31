# Changelog

## [Unreleased]

## [4.8.3] — 2026-12-31

Gamba merges tagged PDFs faster and rejects damaged tag trees when merging PDFs or filling forms.

**Faster**
- Merging ten tagged invoices took 3% less time on Ruby 4.0.10 and 6% less with YJIT, with identical output.

**Fixed**
- A repeated structure element or parent tree node now raises `Prawn::Errors::MalformedPDF`. This prevents repeated work and conflicting page assignments.

## [4.8.2] — 2026-12-21

Gamba aligns columns, measures ligatures and keeps table headers and reused SVGs consistent.

**Fixed**
- Columns respect vertical alignment when given a fixed or minimum height.
- Character spacing accounts for ligatures in the requested font style.
- Alternating table row colors start after all header rows on every page.
- SVG `use` keeps each dimension of the referenced `svg` or `symbol` unless explicitly overridden.
- SVG parsing follows the installed REXML version when attributes lack separating whitespace.

## [4.8.1] — 2026-12-20

Gamba keeps artwork and field values intact when filling forms, and keeps links and page sizes aligned when combining PDFs.

**Fixed**
- Flattening a form keeps page artwork even when its resource name would also have been used for a field.
- A choice field shows the label and saves its export value. You can fill it by label or by code.
- A list keeps its selected row in sync with its value, including when two labels export the same code.
- Filling a text field past its character limit raises `ArgumentError`, including for comb fields and flattened forms.
- `radio_buttons` rejects the reserved value `Off` before adding any buttons. Lowercase `off` remains valid.
- An explicit `page_size` is in points even when the source PDF uses a different unit.
- Links and bookmarks with XYZ destinations follow the target page when it is resized or turned.
- The clickable quadrilaterals of a link move with its rectangle.
- Combining a tagged PDF can recover damaged marked content identifiers in small Flate streams when the parent tree and the original checksum confirm the repair.

## [4.8.0] — 2026-12-17

Gamba's own tables take spans in their cells, so what users type prints as typed without escaping, and inline formatting keeps a `<` that opens no tag.

**New**
- A cell of `table` takes spans, as `text` does (a String, or a Hash of its `text` and `weight`, `italic`, `size`, `color`, `font`, `link`, `underline`), alone or as a cell hash's `content`: they draw what the same words escaped in markup draw, and are never read as markup, `inline_format` or not.

**Fixed**
- Inline formatting keeps a `<` that opens no tag, as in "a < b", "1<2" or "<3", where Prawn drops it; a `<` followed by a letter still opens a tag.

## [4.7.0] — 2026-12-16

Inline formatting gets a documented way to escape user text.

**New**
- `Gamba.escape_markup(text)` escapes `&`, `<` and `>`, the only references inline formatting reads, so user text put between tags draws as typed; `h` and Rails' `tag` helpers also encode `'` and `"`, which the markup draws as `&#39;` and `&quot;`.

## [4.6.1] — 2026-12-13

Text, tables, SVG and merging allocate far less with the same bytes, long paragraphs lay out in linear time, and YJIT no longer slows down render after render; text typed into a form field draws in the field's font, and masks repeated on every page stay on every page.

**Faster** (every PDF byte for byte the same)
- YJIT stays fast across renders: text boxes and table cells no longer get a singleton class each, which made a native catalog slower on every render (4 s, then 7 s) and allocate 25% more.
- A paragraph running over many pages lays out in linear time instead of quadratic: 36 pages in 0.49 s instead of 1.51 s, 3x faster with YJIT too; balanced columns find their cuts by binary search, 30x faster at 1,200 children.
- Text lays out and encodes with 40 to 65% fewer allocations: a justified TrueType report allocates 44% less and takes 22% less CPU (28% with YJIT).
- Tables allocate a fifth less, with lighter strokes, indexed PNGs with transparency and QR codes.
- `Gamba.combine`, `Gamba.split`, `Gamba.sign` and `Gamba.fill` read and write their PDFs with half the allocations (500 labels merged: 691,000 objects, now 350,000), and reading an RC4-encrypted file with a quarter.
- An SVG with a stylesheet renders 4x faster: CSS selectors are matched in Ruby over one walk of the tree instead of through XPath, and sibling selectors over a group of 2,000 shapes take milliseconds instead of up to 42 seconds; drawing SVG allocates up to 62% less.

**Fixed**
- Text a reader types into a form field drawn in a TrueType font draws in that font for Latin text, through a WinAnsi copy of the font written once per document, about 25 KB per form; forms in Helvetica keep the same bytes.
- A masked SVG (a mask, or a clip path of text) drawn on every page by a header, footer or repeater is named in each page's resources, built or streamed: pages after the first no longer lose the mask or show as broken in MuPDF and Poppler.
- A visible signature cuts a long signer name to its line with "..." instead of wrapping it into a line that could pass for another field, and bidi embedding, override and isolate characters no longer reach the signer's `/Name`, tooltip or box.
- A word too wide for its box, broken between its letters, no longer runs out of the box where a pair of its letters is kerned apart, hyphenated and right-to-left text included.

## [4.6.0] — 2026-12-13

Documents write page by page as they are laid out, form fields draw in an embedded font fit for PDF/A and PDF/UA, and combine, split and fill leave nothing behind of the pages and fields they drop.

**Breaking**
- `Gamba.fill(pdf, font: ...)` takes `font:` as the font fields draw in, no longer as the value of a field named `font`.

**New**
- `Gamba.document(to:)` writes each page as soon as the next one starts, with its header, footer and repeaters, and releases it; headers and footers reading `page.total` still work. A 10,000-page statement peaks at 106 MB instead of about 340 MB, in the same time. What needs a page already written (`go_to_page` back to it, `number_pages`, signing, encryption, tagged PDF) raises `Prawn::Errors::PageWritten` or says why. A file name gets its file at close, written beside it until then, and an error or `document.abandon` leaves the previous file untouched.
- Text and choice fields, and `Gamba.fill(..., font:)`, draw their values in an embedded font, so PDF/A and PDF/UA forms carry values that pass veraPDF.

**Faster**
- `write` and `render_file` send the PDF to the file or IO as each object is ready instead of building one string first, with the same bytes: the file's size no longer sits in memory twice.

**Fixed**
- `Gamba.combine` with `pages:`, `Gamba.split` and flattened `Gamba.fill` no longer write anything of the pages left out or the fields flattened (Alt text, a table's `/Summary`, link targets, field values), and form actions left naming no field are dropped instead of resetting or submitting every field.
- `Gamba.combine` keeps each source's form field fonts, renamed where two sources use the same name.
- Signing with a certificate whose common name is a BMP, Universal, T61 or Latin-1 string no longer raises or writes NUL bytes, and the signer's name reads right in `/Name`, the tooltip and the visible box, where a line break in it no longer draws a line of its own.

## [4.5.0] — 2026-12-12

Form fields join the native layout and PDF/UA, PDF/UA documents combine into one, variable fonts draw at any weight, and fonts built to exhaust memory no longer do.

**Breaking**
- `Gamba.document` keeps the ICC profile a JPEG or PNG carries, as the image's `ICCBased` colour space, where it wrote `DeviceRGB` or `DeviceCMYK`. `image_profiles: false` writes device colour as before. Prawn's API is unchanged unless given `image_profiles: true`, and a CMYK JPEG with its profile now goes into PDF/A.

**New**
- `text_field`, `check_box`, `radio_button` and `choice_field` in the native layout, on the document and in every container, each a box placed like an image and written as Prawn's API writes it.
- In a PDF/UA or tagged document, form fields and signatures are tagged (`Form`, with an OBJR where the field is drawn), and every field takes `tooltip:`, which screen readers speak.
- `Gamba.combine` keeps the PDF/UA-1 claim, the title and the metadata when every source claims it and is given whole; the result passes veraPDF. A source keeps its own language and its own custom structure roles, renamed `Note_2`… where an earlier source maps the same name to another role.
- `font "Inter.ttf", variations: {wght: 650}` or `instance: "SemiBold"` draws a variable font at that position, per face in a family.
- `features:` applies OpenType single substitutions, such as tabular figures (`tnum`) and small caps (`smcp`), where the font has them.
- `output_intent:` declares the press's ICC profile as the document's output intent, from Prawn's API and from `Gamba.document`.
- `debug: true` outlines boxes in magenta, the margin box in grey and baselines in blue, without moving anything.
- A native table too wide for its box names the columns that take the most room, why, and how to narrow them.
- `last_resort_font` takes a WOFF 2 font.

**Faster**
- SVGs parse 1.4 to 1.8 times faster, into the same REXML tree, and SVG no longer needs the `matrix` gem.

**Fixed**
- A font whose cmap claims huge code ranges no longer holds tens of megabytes while cached: codes are looked up as text needs them.
- Kerning with `features: [:kern]` stays within the parsing budget: crafted GPOS pair tables no longer allocate gigabytes or take seconds per pair.
- Text with bytes its encoding cannot read, such as truncated UTF-8, raises `Prawn::Errors::IncompatibleStringEncoding` naming them, in every font, where it crashed with `ArgumentError`.
- Text a box cannot hold keeps its soft hyphens when it flows into the next box or page.
- Wrapped text with `character_spacing` stays inside its box.
- A paragraph continued on a new page stays above the bottom margin.
- Font subsets no longer get a name starting with `DF` or `DLC`, which made MuPDF-based readers hint their glyphs and could drop text at a page's edge.
- An SVG whose `viewBox` holds fewer than four numbers, or a nested `<svg>` of zero or negative size, no longer raises; a gradient without coordinates gets its spec defaults instead of `null`.
- `Gamba.fill` reads field names as PDFDocEncoding, and a combined tagged structure with a single or indirect kid is no longer emptied.

## [4.4.0] — 2026-12-04

A tagged document reads aloud as it reads on the page: words apart at the end of a line, list markers as labels, totals under their row's header.

**New**
- `role: :list_label` tags a text directly inside a `role: :list_item` container as the item's label (`Lbl`), its bullet or number, the rest of the item going in its body (`LBody`). `numbering:` on a `role: :list` container (`:decimal`, `:lower_alpha`, `:upper_alpha`, `:lower_roman`, `:upper_roman`, `:disc`, `:circle`, `:square`, `:none`) says how its items are numbered (`ListNumbering`). A label elsewhere raises.
- A native table column takes `header: true`: in a tagged document, its cells are row headers (`TH`, scope `Row`), so a screen reader reads each value with its row's label, as "Total: 319.00".

**Changed**
- CI tests CRuby only, every maintained version: JRuby and `ruby-head` left it.

**Fixed**
- In a PDF/UA or PDF/A-3a document, the last word of a line and the first of the next were read as one ("theSite") where a text wrapped or broke on "\n": a space now ends such a line, past its last glyph, so pages draw as before. Untagged documents are unchanged.

## [4.3.0] — 2026-12-03

A list that runs over several pages keeps its title on each of them.

**New**
- `stack(header: true)` draws the stack's first box again at the top of each page the stack goes on to, as a table does its header row, with the stack's `gap` below it. The header goes to the next page with the start of what follows it; in a tagged document its copies are artifacts and its headings are bookmarked once. A header leaving no room under it raises `CannotFit`.
- A span's `link` is tagged in a PDF/UA or PDF/A-3a document, where it raised: its words are read as a link in their paragraph or cell, with the annotation that opens it, described by those words, and a link wrapped over several lines is one. A link in a header, a footer or a figure, and any other annotation, still raise.

## [4.2.0] — 2026-12-03

A native document lays out, styles and draws without reaching for `document.prawn`: no more text measured by hand, and nothing drawn that PDF/UA refuses.

**New**
- `line_height:` gives a text the pitch of its lines as a ratio of its size, as CSS's `line-height`. What a call tells, `leading` or `line_height`, wins over its style's.
- `width: :fit` sizes a text in a row to its widest line, and `document.text_width` gives that width, measured through the document's styles and fonts.
- `min_height:` keeps a stack or a row at least that high, its content aligned in it, and lets it grow past it.
- `valign: :stretch` draws each container of a row as high as the row, as CSS's `align-items: stretch`.
- `overflow: :shrink_to_line` shrinks a text until it holds on one line, down to `min_size`, where it wraps; it needs no height, and works with `trim: :cap`.
- `wrap: :balance` wraps a text in lines about as wide as one another, as CSS's `text-wrap: balance`.
- `inline_format: true` reads Prawn's tags (`<b>`, `<i>`, `<u>`, `<color>`, `<font>`, `<link>`, `<a>`) into spans, a tag adding to the text's weight and slant; one no span holds raises.
- `columns(count:)` spreads its children, each whole, over balanced columns.
- A table column takes `width: :fit`, its widest cell, and `min_width:`.
- `document.canvas` draws lines and rectangles at fixed places on the page, dashed or transparent, as artifacts of a tagged document.
- `document.missing_glyphs { |character| … }` draws a replacement for a character no font has, instead of raising, once per character.

**Fixed**
- A table in a document of Gamba's own placed its text by Prawn's default 12 pt size, not its `:default` style's. Its text now moves, by a few tenths of a point, in a document whose `:default` style gives another size; one that gives none, and tables in Prawn code with `gamba` blocks, draw as before.

## [4.1.1] — 2026-12-02

A watermark raises when its font cannot draw one of its characters, as the guide says, instead of drawing an empty box.

**Fixed**
- A watermark in a TrueType or OpenType font that has no glyph for one of its characters raises `IncompatibleStringEncoding` naming the watermark and those characters, as the guide says, where it drew an empty box.

## [4.1.0] — 2026-12-01

A span of Gamba's own texts opens a link and underlines its words, as Prawn's inline format does.

**New**
- A span takes `link:`, the URI its words open, and `underline: true`, drawing what Prawn's `<link href>` and `<u>` draw from the same words. A link that is not a non-empty string, or an underline that is not true or false, raises and says what to give.

## [4.0.0] — 2026-12-01

Gamba reads WOFF 2 fonts, falls back to a last-resort font for characters no font has, hyphenates table cells, and its errors say where and why a document fails. Prawn's API is unchanged; four behaviours of Gamba's own API change, hence a major version.

**Breaking**
- `Gamba.split` raises `MalformedPDF` on a PDF without pages instead of returning `[]`, and `Gamba.combine` raises instead of writing a PDF without pages, which is invalid: `ArgumentError` when given no sources or selections that choose no page, `MalformedPDF` when no source has pages.
- In Gamba's own API, a character none of a text's fonts has raises `IncompatibleStringEncoding` naming it, its code point and the fonts tried, where a TrueType font drew an empty box. Register a font that has it in `fallback_fonts`, or set `Gamba.last_resort_font`.
- Gamba's own tables hyphenate their cells by default when their language has patterns, as texts already do, so rows may wrap and grow differently; `cell: {hyphenate: false}` keeps the previous layout.
- Inline-formatted cells of Gamba's own tables are measured at their own size and weight, where they were measured at the document's, so their columns may change width.

**New**
- WOFF 2 fonts load like the TrueType or OpenType font they hold, recognised by their signature. Decoding needs the `brotli` gem (0.8 or later), required only when a WOFF 2 font is read; its work is bounded by the file's size and one decode runs at a time.
- `Gamba.last_resort_font = "path.ttf"` names a font tried, in Gamba's own API, after a text's font and the document's `fallback_fonts`, glyph by glyph and in the matching face. A character no font has raises an error naming it, its code point and the fonts tried, instead of drawing an empty box; invisible characters, separators and spaces never raise.
- Table cells hyphenate in Gamba's own API, in the table's `lang:`, else its containers', the `:default` style's or the document's; `cell: {hyphenate: false}` keeps words whole, and a cell's own `hyphenate:` wins. Prawn's tables hyphenate only when asked, with `cell_style: {hyphenate: "en"}`.
- Errors in Gamba's own API say what failed: the page a box does not fit on, the box with its style and role, the sizes it needs and has, and the closest valid value for a mistyped option, style, alignment, colour or font. Colours and alignments of texts, tables and codes are checked when the box is described.

**Fixed**
- `Gamba.combine` keeps the pages under a page tree node whose type is damaged, refuses ranges without an end at once, reads an IO given twice only once, copies bookmarks written in place, and brings no bookmarks, form or tags from a source that gives no page.
- A PDF version read from a file is one that exists: above 1.7 it is 2.0, an unreadable one claims nothing, and PDF/A and PDF/UA documents stay 1.7 after importing a PDF 2.0 page.
- Texts take the `lang:` of the stack, row or grid around them before the `:default` style's, for hyphenation and for their tag; a table is tagged in the language its cells break in.
- A hyphenated word in a narrow column never ends a line without its hyphen, never leaves a line holding only a hyphen, and moves its accents with their letters.
- An SVG stylesheet selector whose element name is not an XML name, such as `-z rect`, matches nothing instead of raising.
- A WOFF 1 font with a short `head` table, and a file named `.ttc` that is not a collection, raise a clear error.

## [3.4.0] — 2026-12-01

Texts can be trimmed to their capitals, so a box centres what the eye sees, and images can be stretched to a width and a height.

**New**
- `text "AMPLIFIERS", trim: :cap` trims a text to its capitals, as CSS's `text-box: trim-both cap alphabetic`: its box runs from the top of the capitals on its first line to the baseline of its last, so a box given a height centres what the eye sees, where Prawn's centring leaves capitals low. The capitals are those of its first span. A trimmed text neither shrinks nor breaks across pages.
- `font.capital_height` gives how high a font's capitals rise above the baseline, at its size, from its OS/2 table or its AFM metrics.
- `image path, width: 60, height: 60, fit: :fill` stretches an image to its width and height, as Prawn does when given both; images still keep their proportions unless told.

## [3.3.1] — 2026-12-01

An SVG or an image given a width is aligned where `align:` says, in a stack or on the page.

**Fixed**
- An `svg` or an `image` given a `width` in a stack or on the document is aligned as `align:` says: it took no more than its own width there, so `:center` and `:right` left it on the left. In a row, its `width` still reserves its share of the row.

## [3.3.0] — 2026-11-30

SVGs are boxes of Gamba's own API, texts take spans of their own style, words break at line ends in six languages, and `Gamba.sign` signs existing PDFs visibly and encrypted ones with their password.

**New**
- `svg` places an SVG as a box of Gamba's own API, on the document and in stacks, rows, grids, headers and footers: from markup, a path, an IO or an Active Storage attachment, sized like an image (`width:` or `height:` keeps its proportions, both fit it within them) and aligned with `align:`. Web requests stay off unless `enable_web_requests: true`, and `warnings: :raise` or `:ignore` replaces the warning on what it could not draw.
- `hyphenate: "en"` breaks words at the end of lines with TeX's hyphenation patterns, for English, French, German, Spanish, Italian and Dutch, on `text`, `formatted_text`, `text_box`, `formatted_text_box` and `height_of`; `hyphenate: true` takes the document's `lang:`. A broken word ends with a soft hyphen, so copied text gives back the whole word. Prawn's API leaves it off unless asked.
- `Gamba.sign` takes `appearance:` to show the signature in a box on the page it names, as a document's `sign` does.
- `Gamba.sign(pdf, password:)` signs an encrypted PDF with its user or owner password, RC4 or AES; what it appends is encrypted with the file's own key.
- `text` takes spans in place of a string, `["Lane ", {text: "12", size: 20, weight: :bold}]`: each span is a string, or a hash of its text and the `font`, `size`, `weight`, `italic` or `color` it changes, and they draw what Prawn's `inline_format` draws from the same words in markup. A span can drop its text's bold or italic, and one given a size keeps it when its text shrinks, as in Prawn.

**Changed**
- Gamba's own API hyphenates a text whose `lang:`, or the document's, has patterns: native documents that set `lang:` may break lines differently. `hyphenate: false` keeps a text's words whole.
- SVG stylesheets are read by Gamba itself: the gem no longer depends on `css_parser` and `addressable`, and loads 24 fewer files.

**Fixed**
- An SVG stylesheet whose `@import` path holds a colon no longer raises `Addressable::URI::InvalidURIError`, and a selector such as `1` no longer raises `REXML::ParseException`: the import goes to the loaders, which warn, and the selector matches nothing.
- `assert_pdf_text` finds text holding `€`, any other character outside ASCII, `&`, `<` or `"`, which it never matched.

## [3.2.0] — 2026-11-30

A stack kept together that is taller than a page splits across pages instead of failing the document.

**Changed**
- A `keep_together: true` stack taller than an empty page no longer raises `CannotFit`: it behaves like CSS's `break-inside: avoid`, kept whole whenever it fits, otherwise starting on a new page and breaking there, its background, border and radius drawn around each part. Boxes kept with it by `keep_with_next:` stay right above its first lines. A stack or grid given a `height:` still never breaks, and a row never breaks: indent such a stack with a plain stack's padding instead.

**Fixed**
- A heading kept with a stack that has a background or a border counts that stack's bottom padding, so it no longer stays alone at the bottom of a page when only that padding is missing.

## [3.1.0] — 2026-11-30

Native boxes take a fixed height, align their content vertically, shrink their text to fit and round their corners, so a label of fixed zones is drawn without Prawn's grid and bounding boxes.

**New**
- Stacks, rows and grids take `height:` in points, and `valign: :top`, `:center` or `:bottom` places their content within it, a text where Prawn's `text_box valign:` puts it. Content higher than the box raises `CannotFit` saying by how much, and a box given a height never splits across pages.
- `text "…", overflow: :shrink_to_fit` shrinks a text until it fits the height its box leaves it, by Prawn's steps, down to `min_size:` (5 pt unless told). A text that still does not fit raises `CannotFit`, where Prawn cut it silently.
- Containers take `radius:`: their background and border get rounded corners, drawn as Prawn's `fill_and_stroke_rounded_rectangle` draws them.

## [3.0.0] — 2026-11-29

`require "gamba"` loads Gamba on its own, with Prawn's names on request, and signatures are PAdES: timestamped, with keys kept in an HSM, on existing and encrypted PDFs.

**Breaking**
- `require "gamba"` no longer defines `Prawn` or `PDF`: Prawn's API is `Gamba::Prawn` (`Gamba::Prawn::Document`), and Gamba loads beside the prawn gem. Code written for Prawn needs `gem "gamba", require: "gamba/prawn"` in its Gemfile, or `require "gamba/prawn"`, which gives these modules Prawn's names as before. `require "prawn"`, `"prawn/table"`, `"prawn-svg"` and `"pdf/core"` no longer load Gamba: `require "gamba/prawn"` replaces them all, and `require "gamba/measurement_extensions"` replaces `require "prawn/measurement_extensions"`.

**New**
- `sign` writes a PAdES baseline signature (`ETSI.CAdES.detached`) in place of a PKCS#7 one. `timestamp: "https://tsa.example.com"` adds an RFC 3161 timestamp from that authority, PAdES B-T; a callable in place of the URL carries the request. Nothing leaves the process without it.
- `sign(certificate:, signer: ->(digest) { hsm.sign(digest) })` signs with a key kept in an HSM or a cloud service, RSA or ECDSA.
- `Gamba.sign(pdf, certificate:, key:)` signs an existing PDF by appending to it, so signatures already there stay valid.
- `sign` works with `encrypt_document`, RC4 or AES-256.
- `Gamba.document(fallback_fonts: ["DejaVu"])` and `document.fallback_fonts` name the families tried for characters a text's font lacks, and a standard font's error names the missing character.
- WOFF 1.0 web fonts work wherever a TrueType or OpenType font does, drawing the same document as their TTF; WOFF 2 raises saying it needs converting.
- `Gamba.combine` keeps tagged sources tagged: their structure trees join under one root, in order, and pages left out leave it.

**Fixed**
- `sign` named its signature field `Signature1` even when the form had a field of that name: it takes the first free name.
- An SVG's `style` and `transform` attributes, and an image's `svgView` fragment, read in linear time on every Ruby: a crafted one took time quadratic in its length on regular expression engines that backtrack.

## [2.3.0] — 2026-11-28

Invoices write every Factur-X profile and read back, PDFs take form fields and signatures, combine picks pages and keeps bookmarks and forms, and print files get spot colours and a bleed.

**Breaking**
- Under `pdf_a:`, a CMYK colour, gradient or JPEG raises `Prawn::Errors::PdfAViolation`, and so does a watermark's CMYK `color` when the document is made: Gamba's PDF/A has an sRGB output intent, so these wrote a file veraPDF refuses. Give the colours as RGB, and convert CMYK JPEGs.
- A `Gamba::Invoice` buyer given a `tax_registration` raises `ArgumentError`: EN 16931 gives one to the seller only (BT-32), and every Factur-X validator refused it.

**New**
- `to_xml` and `factur_x` write every Factur-X profile, `profile: :minimum`, `:basic_wl`, `:basic`, `:en16931` or `:extended`, each with the part of the invoice its schema holds, all validated by Mustang. ZUGFeRD 2.1 and later is the same format.
- `Gamba::Invoice.from_xml` reads the XML of a basic, EN 16931 or extended invoice back into an invoice, and raises when the totals it computes differ from those the XML states.
- Form fields a reader fills in: `text_field` (one line, multiline, password, comb), `check_box`, `radio_buttons` and `choice_field`, each drawn by an appearance of its own so every viewer shows it alike.
- `Gamba.fill(pdf, "name" => "Alice", flatten: true)` sets the fields of an existing form by name, drawing their appearances anew and dropping its JavaScript, and with `flatten:` draws the values into the pages.
- `sign(certificate:, key:, chain:, reason:, location:)` signs the document when it is written, a PKCS#7 detached signature that Acrobat and Poppler verify, valid under PDF/A; `appearance:` shows it in a box on a page.
- `Gamba.combine` takes `{pdf:, pages:, rotate:, outline:}` to pick, reorder and turn pages and group a source's bookmarks under a title; bookmarks and form fields come along, links and named destinations land on the copied pages, and fields named alike are renamed.
- `Gamba.split(pdf, every: 2)` and `Gamba.page_count(pdf)`.
- `spot_color("PANTONE 185 C", cmyk: [0, 91, 76, 0], tint: 0.4)` paints with a press's ink, and `bleed:` and `crop_marks: true` grow each page around its trimmed size for print.
- The gem ships RBS signatures in `sig/` for Prawn's API and Gamba's own.
- An unknown option, style or font names the closest valid one: `unknown option :colr (did you mean :color?)`.
- Lighter files with the same pages: text is written as literal strings instead of hexadecimal, about 6.7% lighter for text-heavy documents, and embedded TrueType subsets use the short glyph offset table.

**Fixed**
- An encrypted document's encryption dictionary is an object of its own: veraPDF no longer warns on every AES-256 file that it cannot decrypt its strings.
- A watermark whose font is unknown, or cannot draw its text, raises an error naming the watermark instead of a bare `UnknownFont` or `IncompatibleStringEncoding` from inside `render`.
- Page numbers and repeaters drawn on a page a block flowed off keep the colour in effect before the block, where a colour set after it leaked onto them.
- Tagged PDF: an imported page is no longer refused for text spelling `BDC` or for optional-content layers, and is refused for marked content in the forms it draws; a box that cannot fit, rescued, leaves no empty element; a deleted page leaves the structure tree; rendering twice writes the structure tree, metadata, ICC profile and Factur-X attachment once.
- `save_font` no longer loads the default font family when the text names its own font, and a `:default` style without a font unsets the PDF/A default family.

## [2.2.0] — 2026-11-27

Encrypted documents open in Preview and Safari, and can use AES-256; a watermark takes one option; invoices write their own Factur-X XML.

**New**
- `watermark: "Draft"`, or a hash with its `text`, `font`, `style`, `size`, `angle`, `color` and `opacity`, draws a text along each page's diagonal, beneath its content, on `Prawn::Document` and `Gamba.document`. It is drawn when the document renders, so a font registered later is used, written once per page size, and tagged as a watermark artifact.
- `encrypt_document(algorithm: :aes_256)` writes the standard security handler's revision 6 in place of 40-bit RC4, which stays the default. Its key, salts and initialization vectors are random, so two renders differ; modification and annotations refused also refuse assembly and form filling, as under RC4.
- `Gamba::Invoice` holds an invoice as data with exact amounts, computes its totals and VAT breakdown as EN 16931 sets, and writes its EN 16931 XML; `factur_x invoice` embeds it.
- Writing an invoice's XML checks the EN 16931 business rules its data can break, and with `rules: :fr` the French e-invoicing rules, raising `Gamba::Invoice::RuleViolation` with every broken rule by its id.
- Released gems carry a Sigstore attestation.
- The site publishes `llms.txt` and `llms-full.txt`, the guide and API for coding agents.

**Fixed**
- Encrypted documents open in Apple's PDF engine (Preview, Safari on macOS and iOS, Quick Look): their catalog is no longer packed in the object stream, which Core Graphics cannot read once encrypted.
- Strings in the dictionary of a stream, such as an imported image's indexed palette, are encrypted with the rest of an encrypted document, where they read back as garbage.
- A date in a time zone with minutes, such as +05:30, keeps them, where Prawn writes +05'00'.

## [2.1.0] — 2026-11-21

Gamba gets an API of its own next to Prawn's, `Gamba.document`: layout described in boxes instead of computed, tables with named columns, barcodes, PDF templates, Rails rendering, test assertions and tagged PDF/UA.

**Breaking**
- `pdf_a:` accepts only `true`, `false`, `nil`, `:a` and `:b`, and raises `ArgumentError` on anything else instead of ignoring it.

**New**
- `Gamba.document` builds a document with an explicit receiver (no `instance_eval`), named styles, and options checked against typos; `gamba { |document| ... }` opens it inside existing Prawn code, and `document.prawn` reaches Prawn's API from it.
- Layout in boxes: `stack`, `row` and `grid(columns:)`, with `gap`, `padding`, `background` and borders; pages break between children and inside paragraphs and tables, decorated stacks included, which draw their frame on each page.
- Typesetter page breaks: `widows` and `orphans` (2 lines each by default) and `keep_with_next`, usable in named styles; `page_break` starts a new page.
- `header` and `footer` built for each page with its `number` and the real `total`, their room taken from the page.
- Native tables with named columns: rows as hashes or objects, per-column `title`, `width`, `align` and font, a header repeated on every page, `stripes`, and cells measured in the font they draw in.
- `image`, `table`, `pdf_page`, `qr_code`, `barcode` and `data_matrix` are boxes of the layout, with `align`.
- `pdf_page` draws a page of an existing PDF like an image, and `background_pdf` puts a letterhead under every page (also `start_new_page(background_pdf:)`); each page is written once.
- Vector barcodes in pure Ruby: QR codes (versions 1 to 40, all levels), Code 128, EAN-13, EAN-8, Code 39, ITF-14 with check digits, and DataMatrix ECC 200.
- Tagged PDF: `pdf: :ua` writes PDF/UA-1 and `pdf_a: :a` PDF/A-3a from the boxes' `role:` (headings, paragraphs, lists, figures with `alt:`, tables) and `lang:`, headers, footers and decoration as artifacts; what breaks the standard raises `PdfUaViolation` or `PdfAViolation`. Headings also make the PDF's bookmarks, tagged or not.
- Rails: `render pdf:` in controllers, `.pdf.rb` templates drawing on `document` with the view's helpers, `Gamba.eager_load!` before Rails eager loads, and Active Storage attachments read by `image` and `pdf_page` without a temporary file. No Rails dependency.
- Test helpers: `require "gamba/minitest"` (`assert_pdf_text`, `assert_same_pages`, `assert_valid_pdf`, `assert_pdf_a`) and `require "gamba/rspec"` (`have_pdf_text`, `have_same_pages_as`, `be_a_valid_pdf`, `be_pdf_a`), with failures that say what the page reads instead.
- Unknown faces in Gamba's own API raise an `ArgumentError` saying what to name instead, such as the family `Courier` with `weight: :bold` rather than `Courier-Bold`.

**Faster**
- Text in a font loaded with `features: %i[liga kern]` is no longer about three times slower to render than without them: shaping builds nothing per glyph and reads each kerned pair once per document, for the same bytes.

**Fixed**
- `Gamba.combine` gives a copied page without resources an empty dictionary, as ISO 32000-1 requires; qpdf 12.4 warned about such pages.

## [2.0.2] — 2026-11-07

SVGs that users send can no longer crash or stall a server through `<use>`, `<image>` or `<tref>`.

**Fixed**
- An SVG loaded through `<use>` or `<image>` is checked like the document, attributes included: a `data:` URL nested
  thousands of levels deep overflowed the stack, and entities in an attribute raised `RuntimeError`.
- `<tref>` draws through the `<use>` path: a tref inside its own text no longer overflows the stack, one to a missing
  id no longer raises `NoMethodError`, and trefs doubling at each level stop at the 20,000-element budget.
- Embedded SVG images share the budget of the SVG that embeds them and stop at 16 levels, and `data:` URLs are
  decoded once per document.
- An `@font-face` that is not a font becomes a warning, and a table with no cells draws nothing instead of raising
  `NoMethodError`.
- addressable 2.9.1 or later is required: before it, an `@import` path took quadratic time to resolve
  (GHSA-qq38-m9mg-xjj5).

## [2.0.1] — 2026-11-06

Fonts, images, SVGs and PDFs that users send can no longer hang a server, exhaust its memory or crash it.

**Faster**
- Packed indexed transparency in PNGs goes through a byte table: 4 seconds instead of 48 on an 8 KB file.
- Inline formatting tokenizes in linear time and dedupes repeated styles: `"<a" * 40_000` took 5.8 seconds, and `"<b>x" * 8000` used 401 MB.

**Fixed**
- SVG ids are read once instead of through XPath built from the id, which could be injected and scanned the whole document for each missing id. `<use>` cycles are skipped, `<use>` draws at most 20,000 elements, gradient cycles paint nothing, nesting stops at 256 levels, and an SVG's `@font-face` faces no longer replace the application's fonts once it is drawn.
- Composite glyph cycles end, overlapping cmap ranges raise `TrueType::Error`, and malformed name tables or `.otf`/`.ttf` outline mismatches no longer crash. The parsed font cache keeps 64 files.
- Truncated or zero-sized JPEGs raise `FormatError`, and a PNG without a full row is still written.
- An encrypted PDF's `/ID` mixes in the passwords, so it can no longer be used to check guesses at the content, and `owner_password: :random` uses SecureRandom.
- PDF/A metadata with control characters raises `PdfAViolation`, `Gamba.combine` no longer writes NaN for huge reals, and SVG never writes NaN or Infinity.

## [2.0.0] — 2026-11-05

PrawnX is now Gamba, at levups/gamba, and text that overflows onto a page that already exists keeps the state it was drawn with.

**Breaking**
- The gem is named `gamba`: write `gem "gamba"` in your Gemfile in place of `gem "prawnx"`. `require "prawn"`, `require "prawn/table"` and `require "prawn-svg"` keep working.
- The `PrawnX` module is now `Gamba` (`Gamba.combine`, `Gamba.eager_load!`, `Gamba::VERSION`, `Gamba::TrueType::Error`). `Prawn` and `PDF` are unchanged.
- PDFs name `Gamba` as their Creator and Producer, instead of `PrawnX`.

**Fixed**
- Text overflowing onto a page that already exists, after `go_to_page` back to an earlier one, keeps its `transparent` or `blend_mode` block, its colours, line settings and gradient there, as on a new page; Prawn draws it opaque and in that page's own colours.
- After `forget_text_rendering_mode!`, ending a `text_rendering_mode` block or drawing text no longer writes `Tr` without its operand, which Prawn does and which made Poppler drop the text after it.
- A font with no `post` table, or a short one, embeds instead of crashing with `NoMethodError`.

## [1.1.0] — 2026-11-05

Page breaks now keep the whole state a page was drawing with, and what is added to a page later no longer inherits
blocks that ended elsewhere.

**Fixed**
- `text_rendering_mode`, `character_spacing`, `word_spacing`, `horizontal_text_scaling` and `rise` blocks whose
  text crosses a page break keep their setting on the next page, where Prawn lays the text out with it but draws
  it without, overflowing the margin.
- A `blend_mode` set without a block, and a fill or stroke gradient, still apply after a page break, where Prawn
  falls back to the Normal blend mode and to the colour set before the gradient.
- Page numbers, repeaters and content drawn again through `go_to_page` on a page a block crossed are drawn outside
  that block once it ended, with the settings in effect before it: since 1.0.1 they came out faded, rotated or
  recoloured on every page a `transparent` or `blend_mode` block crossed (Prawn does it on the first one).

## [1.0.1] — 2026-11-04

Text layout up to 26% faster, page breaks that keep what the page was drawing with, and corrupted fonts and
PNGs refused cleanly instead of crashing.

**Faster**
- Text-heavy documents render 15% faster without JIT and 26% faster with YJIT, with 62% fewer allocations;
  catalogs and invoices 6% faster without JIT and 8% with YJIT (Ruby 4.0, similar on 3.3). Same PDFs, byte for
  byte.

**Fixed**
- A `transparent` or `blend_mode` block whose content crosses a page break keeps its opacity and blend mode on
  the next page, and the colours, line width, dash, cap and join styles set before it still apply once it ends,
  where Prawn draws opaque, in the Normal blend mode, then black with thin solid lines.
- Nested blocks saving the graphics state (`transparent`, `rotate`…) that cross a page break no longer raise
  `EmptyGraphicStateStack` when they end together, where Prawn raises.
- A space is encoded in the font subset of the character before it, as Prawn does: the text operators match
  Prawn's again, and so does the text extracted from the PDF.
- TrueType fonts with a format 6 or 10 cmap map every character to its glyph, as in Prawn, and opt-in GPOS
  kerning reads format 1 class definitions correctly.
- A corrupted font (`unitsPerEm` of zero, a table too short, a truncated glyph) raises
  `Gamba::TrueType::Error` instead of `FloatDomainError`, `ArgumentError` or nil metrics.
- A PNG with an alpha channel no longer takes gigabytes of memory on very wide rows, nor fails with
  `ArgumentError: argument too big` on TruffleRuby when its data fills no row.

## [1.0.0] — 2026-11-04

First release by Level UP Solutions: Prawn 2.5, prawn-table 0.2.2 and prawn-svg 0.40.4 in one gem, rewritten for
speed. Same API and same pages as Prawn, pixel for pixel, in lighter files.

**Breaking**
- Gamba refuses to load next to the prawn gem; `require "prawn/table"` and `require "prawn-svg"` keep working.
- SVG images fetch nothing from the web unless `enable_web_requests: true`.
- Requires Ruby 3.3 or later, every Ruby still maintained.

**New**
- Opt-in beyond Prawn: OpenType ligatures and GPOS kerning per font, CFF (`.otf`) fonts, PDF/A-3b and Factur-X,
  `Gamba.eager_load!` before a server forks.
- `Gamba.combine(sources, page_size:, orientation:)` puts the pages of PDFs written elsewhere in one file, in
  place of combine_pdf.
- `Gamba::VERSION` is the gem's; `Prawn::VERSION` stays 2.5.0, the API reproduced.

[Unreleased]: https://github.com/levups/gamba/compare/v4.8.3...HEAD
[4.8.3]: https://github.com/levups/gamba/compare/v4.8.2...v4.8.3
[4.8.2]: https://github.com/levups/gamba/compare/v4.8.1...v4.8.2
[4.8.1]: https://github.com/levups/gamba/compare/v4.8.0...v4.8.1
[4.8.0]: https://github.com/levups/gamba/compare/v4.7.0...v4.8.0
[4.7.0]: https://github.com/levups/gamba/compare/v4.6.1...v4.7.0
[4.6.1]: https://github.com/levups/gamba/compare/v4.6.0...v4.6.1
[4.6.0]: https://github.com/levups/gamba/compare/v4.5.0...v4.6.0
[4.5.0]: https://github.com/levups/gamba/compare/v4.4.0...v4.5.0
[4.4.0]: https://github.com/levups/gamba/compare/v4.3.0...v4.4.0
[4.3.0]: https://github.com/levups/gamba/compare/v4.2.0...v4.3.0
[4.2.0]: https://github.com/levups/gamba/compare/v4.1.1...v4.2.0
[4.1.1]: https://github.com/levups/gamba/compare/v4.1.0...v4.1.1
[4.1.0]: https://github.com/levups/gamba/compare/v4.0.0...v4.1.0
[4.0.0]: https://github.com/levups/gamba/compare/v3.4.0...v4.0.0
[3.4.0]: https://github.com/levups/gamba/compare/v3.3.1...v3.4.0
[3.3.1]: https://github.com/levups/gamba/compare/v3.3.0...v3.3.1
[3.3.0]: https://github.com/levups/gamba/compare/v3.2.0...v3.3.0
[3.2.0]: https://github.com/levups/gamba/compare/v3.1.0...v3.2.0
[3.1.0]: https://github.com/levups/gamba/compare/v3.0.0...v3.1.0
[3.0.0]: https://github.com/levups/gamba/compare/v2.3.0...v3.0.0
[2.3.0]: https://github.com/levups/gamba/compare/v2.2.0...v2.3.0
[2.2.0]: https://github.com/levups/gamba/compare/v2.1.0...v2.2.0
[2.1.0]: https://github.com/levups/gamba/compare/v2.0.2...v2.1.0
[2.0.2]: https://github.com/levups/gamba/compare/v2.0.1...v2.0.2
[2.0.1]: https://github.com/levups/gamba/compare/v2.0.0...v2.0.1
[2.0.0]: https://github.com/levups/gamba/compare/v1.1.0...v2.0.0
[1.1.0]: https://github.com/levups/gamba/compare/v1.0.1...v1.1.0
[1.0.1]: https://github.com/levups/gamba/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/levups/gamba/releases/tag/v1.0.0
