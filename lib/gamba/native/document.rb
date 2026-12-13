# frozen_string_literal: true

require_relative "layout"
require_relative "table"
require_relative "band"
require_relative "canvas"
require_relative "debug_overlay"

module Gamba
  # Gamba's own API, over a Prawn::Document that stays reachable through #prawn. Blocks receive this object,
  # options are keywords, and an unknown one raises instead of being ignored.
  class Document
    include Layout::Builder

    OPTIONS = %i[
      page_size page_layout margin left_margin right_margin top_margin bottom_margin background info print_scaling
      pdf_a pdf lang background_pdf background_pdf_page watermark bleed crop_marks fallback_fonts debug
      output_intent image_profiles to
    ].freeze
    TEXT_ATTRIBUTES = Layout::Styles::TEXT_ATTRIBUTES
    # No Prawn page to match here, so fonts that have ligatures and GPOS kerning use them.
    DEFAULT_FONT_FEATURES = %i[liga kern].freeze
    FONT_FACE_OPTIONS = %i[file variations instance].freeze
    # Images keep the colours their ICC profile gives them, as browsers show them; image_profiles: false paints
    # their values as device colour, as Prawn does.
    DEFAULT_PRAWN_OPTIONS = {image_profiles: true}.freeze

    def initialize(prawn = nil, **options)
      Layout::Styles.check_options(options, OPTIONS)
      fallbacks = options.delete(:fallback_fonts)
      debug = options.delete(:debug)
      destination = options.delete(:to)
      raise ArgumentError, "to: is given to Gamba.document, not to a document of Prawn's code" if prawn && destination
      raise ArgumentError, "debug: true draws over every page at the end, and to: writes each page as the next one starts: give one of them" if debug && destination

      @prawn = prawn || Prawn::Document.new(DEFAULT_PRAWN_OPTIONS.merge(options))
      Layout::DebugOverlay.attach(@prawn, debug)
      @styles = Layout::Styles.new(@prawn, DEFAULT_FONT_FEATURES, prawn_code: !prawn.nil?)
      fallback_fonts(*fallbacks) if fallbacks
      # Last: an option refused leaves no file.
      @prawn.__send__(:gamba_stream_to, destination) if destination
    end

    # The families tried, in order, for each character the text's own font lacks: registered with register_font,
    # before or after this call.
    def fallback_fonts(*families)
      raise ArgumentError, "fallback_fonts takes family names, such as \"DejaVu\"" unless families.all? { _1.is_a?(String) && !_1.empty? }

      @prawn.fallback_fonts(families)
      self
    end

    # The Prawn document underneath. Boxes still waiting for the one they are kept with are placed first, so what
    # Prawn draws next comes after them.
    def prawn
      place_kept
      @prawn
    end

    # Called once per document with each character that neither a text's font, nor the fallback fonts, nor
    # Gamba.last_resort_font has, instead of raising: the block returns what to draw in its place, in the first of
    # those fonts that has it, or "" to leave it out. A text is measured several times: the answer is kept.
    def missing_glyphs(&replacement)
      raise ArgumentError, "missing_glyphs takes a block, which receives the character and returns what to draw in its place" unless replacement

      replacement_by_character = {}
      @prawn.missing_glyph_replacement = ->(character) { replacement_by_character.fetch(character) { replacement_by_character[character] = yield(character) } }
      self
    end

    # Each face is a file, or a hash of a variable font's file and its position: {file:, variations: {wght: 700}}
    # or {file:, instance: "Bold"}.
    def register_font(family, normal:, bold: nil, italic: nil, bold_italic: nil, features: DEFAULT_FONT_FEATURES)
      faces = {normal:, bold:, italic:, bold_italic:}.compact
      prawn.font_families[family] = faces.transform_values { |face| font_face(face, features) }
      self
    end

    # Text attributes under a name: text "…", style: name. The :default style applies to every text; in PDF/A and
    # PDF/UA its font is also the document's default, which Prawn's code starts from: Helvetica, Prawn's,
    # cannot be embedded. It is looked up when first used, so it may be registered after.
    def style(name, **attributes)
      @styles.define(name, attributes)
      font = attributes[:font]
      @prawn.default_font_family = font if name == Layout::Styles::DEFAULT_STYLE && (@prawn.pdf_a? || @prawn.pdf_ua?)
      self
    end

    # A spot colour for color:, background: and border colours: see Prawn::Graphics::Color#spot_color.
    def spot_color(name, cmyk: nil, rgb: nil, tint: 1)
      @prawn.spot_color(name, cmyk:, rgb:, tint:)
    end

    def text(content, style: nil, **attributes)
      add(Layout::Text.new(**@styles.text_arguments(content, style, attributes)))
    end

    # How wide the text would be drawn, its widest line unwrapped, in points: the width width: :fit gives it in a row.
    def text_width(content, style: nil, **attributes)
      Layout::Text.new(width: :fit, prawn: @prawn, **@styles.text_arguments(content, style, attributes)).width
    end

    # Lines and rectangles at fixed places on the current page, outside the flow (Layout::Canvas): the boxes waiting
    # for a next one are placed first.
    def canvas
      raise ArgumentError, "canvas takes a block, which receives the canvas to draw lines and rectangles on" unless block_given?

      canvas = Layout::Canvas.new(@prawn)
      prawn.tag_artifact { @prawn.canvas { yield canvas } }
      self
    end

    # What follows starts at the top of a new page, the boxes waiting for a next one placed first.
    def page_break
      prawn.start_new_page
      self
    end

    # Drawn at the top of every page from this one on. The block receives a stack to fill and the page, which
    # answers number and total; gap is the room left between the header and the body.
    def header(gap: 0, &block)
      declare_band(:header, gap, block)
    end

    def footer(gap: 0, &block)
      declare_band(:footer, gap, block)
    end

    # Embeds the invoice's Factur-X XML: a Gamba::Invoice, or the XML as a String. The document is a PDF/A one.
    def factur_x(invoice, profile: :en16931, rules: :en16931, filename: PdfA::FACTUR_X_FILENAME, description: "Factur-X invoice")
      @prawn.factur_x(invoice, profile:, rules:, filename:, description:)
      self
    end

    # Signs the document when it is written: see Gamba::Signing#sign.
    def sign(certificate:, key: nil, signer: nil, chain: [], timestamp: nil, reason: nil, location: nil, contact: nil, signed_at: Time.now, appearance: nil, tooltip: nil)
      @prawn.sign(certificate:, key:, signer:, chain:, timestamp:, reason:, location:, contact:, signed_at:, appearance:, tooltip:)
      self
    end

    def to_s
      prawn.render
    end
    # Patched by a subclass or a plugin, to_s is what write writes.
    TO_S = instance_method(:to_s)

    # Writes what is left of a document given to: (Gamba.document(to:) does it after its block): the last page,
    # the fonts, the page tree and the outline. A file name gets its file only then.
    def close
      place_kept
      @prawn.__send__(:gamba_close_stream)
      self
    ensure
      @prawn.__send__(:gamba_abandon_stream)
    end

    # Stops writing a document given to: and leaves the rest out: a file name keeps the file it had, or gets none,
    # and an IO keeps the incomplete file written to it so far. Gamba.document(to:) does it when its block raises or
    # is left early; without a block, call it where close will not be reached. Nothing happens once closed.
    def abandon
      raise ArgumentError, "the document is not being written: Gamba.document(to:) writes it" unless @prawn.gamba_streaming?

      @prawn.__send__(:gamba_abandon_stream)
      self
    end

    # Writes the file to an IO (a Tempfile, a delegator answering to_io), anything else that appends, answering write
    # and << but not to_path (a socket, a Rack 3 stream, a StringIO), or a file name (a String, a Pathname, an upload
    # answering to_path but not write), in pieces: each stream goes out once compressed, and the file is never held
    # whole in memory. Any other object answering write, which may keep only what it was last given or upload it, gets
    # the whole file in one write, as before.
    def write(destination)
      # A patched to_s, or a Prawn::View or a delegator, which forward public methods only: the whole file, as before.
      if Kernel.instance_method(:method).bind_call(self, :to_s).unbind != TO_S || !(Gamba::Prawn::Document === prawn) # rubocop:disable Style/CaseEquality -- a forwarder may answer is_a? for its document
        destination.respond_to?(:write) ? destination.write(to_s) : File.binwrite(destination, to_s)
      elsif Prawn::Document::Streaming.appends?(destination)
        prawn.__send__(:gamba_render_to, destination)
      elsif !destination.respond_to?(:write) || (defined?(::Pathname) && destination.is_a?(::Pathname))
        prawn.__send__(:gamba_render_to_file, destination)
      else
        destination.write(to_s)
      end
      self
    end

    private

    # Whether the document given to: is still being written; read without prawn, which places what is kept first.
    def gamba_stream_open?
      @prawn.__send__(:gamba_stream_open?)
    end

    def gamba_stream_failed?
      @prawn.__send__(:gamba_stream_failed?)
    end

    def font_face(face, features)
      return {file: face, features:} unless face.is_a?(Hash)

      Layout::Styles.check_options(face, FONT_FACE_OPTIONS)
      raise ArgumentError, "a face given as a hash names its font with file:, such as {file: \"Inter.ttf\", variations: {wght: 700}}" unless face[:file]

      face.merge(features:)
    end

    def declare_band(name, gap, block)
      raise ArgumentError, "the #{name} takes a block, which receives a stack and the page" unless block
      raise ArgumentError, "the #{name} is already declared: a document has one" if (@bands ||= {}).key?(name)

      @bands[name] = Layout::Band.new(prawn, @styles.without_bookmarks, name, gap, block).tap(&:reserve)
      self
    end

    # A box of the document is placed as soon as it is described, from the cursor, which it leaves below; one
    # kept with the next waits for it, and they are placed together.
    def add(box)
      raise ArgumentError, "grow shares the width of a row: it means nothing on the document" if box.grow
      raise ArgumentError, "#{Layout::Text::SHRINKING_NEEDS_A_HEIGHT}, not on the document" if box.shrinks?

      if @kept.nil? && !box.keep_with_next
        place(box)
      else
        (@kept ||= Layout::Group.new(@styles)).push(box)
        place_kept unless box.keep_with_next
      end
      self
    end

    def place_kept
      return unless @kept

      kept = @kept
      @kept = nil
      place(kept)
    end

    def place(box)
      bounds = @prawn.bounds
      cursor = Layout::Cursor.new(@prawn)
      box.flow_tagged(@prawn, cursor, bounds.absolute_left, [box.stacked_width || bounds.width, bounds.width].min)
      @prawn.y = cursor.y
    end
  end
end
