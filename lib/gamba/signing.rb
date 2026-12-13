# frozen_string_literal: true

require "openssl"
require_relative "signing/cms"
require_relative "signing/timestamp"

module Gamba
  # A digital signature over the whole document (ISO 32000-1 §12.8): a PKCS#7 detached signature of every byte but
  # its own, in an invisible signature field of the first page, as Acrobat and Poppler verify it. The signature is
  # computed once the file is written, in the room reserved for it.
  module Signing
    # Room for the DER signature, certificates included: a chain of three 4096-bit certificates takes about 6 KB.
    SIGNATURE_BYTES = 16_384
    BYTE_RANGE_PLACEHOLDER = [0, 9_999_999_999, 9_999_999_999, 9_999_999_999].freeze
    # Annotation flags Print and Locked.
    SIGNATURE_WIDGET_FLAGS = 4 | 128
    # Signatures exist, and the file is to be saved by appending to it (ISO 32000-1 table 219).
    SIGNATURES_EXIST_APPEND_ONLY = 3

    # Signs the document when it is rendered, with certificate (OpenSSL::X509::Certificate) and its private key, or a
    # signer for a key kept elsewhere (an HSM, a cloud service): a callable taking the SHA-256 digest to sign and
    # returning the signature, PKCS#1 v1.5 for RSA, DER for ECDSA. chain holds the intermediate certificates to include.
    # timestamp: an RFC 3161 authority's URL, or a callable taking the request's DER and returning the response's,
    # makes it PAdES B-T: nothing leaves the process without it. reason, location and contact are shown by viewers.
    # appearance: {page:, at: [x, y], width:, height:, size:} shows the signature in a box, at: its top left corner in
    # points from the page's lower left one: the signer, the time, the reason and the location, in Helvetica.
    # tooltip: names the field for screen readers; a tagged document reads it last, in a Form element, named
    # "Signature of" the certificate's holder unless told.
    def sign(certificate:, key: nil, signer: nil, chain: [], timestamp: nil, reason: nil, location: nil, contact: nil, signed_at: Time.now, appearance: nil, tooltip: nil)
      gamba_refuse_when_streaming("sign", "a signature covers the whole file, written before it")
      signing = Signing.options(certificate:, key:, signer:, chain:, timestamp:, reason:, location:, contact:, signed_at:)
      tooltip = Forms.tooltip(tooltip)
      require_tooltip("the signature", tooltip) unless tooltip.nil?

      box = appearance && Signing.box(appearance)
      raise Prawn::Errors::PdfAViolation, "PDF/A embeds every font, and a visible signature draws in Helvetica: sign without appearance" if box && pdf_a?
      raise Prawn::Errors::PdfUaViolation, "PDF/UA embeds every font, and a visible signature draws in Helvetica: sign without appearance" if box && pdf_ua?

      @signing = signing.merge(appearance: box, tooltip:)
      self
    end

    # The options of a signature, checked: see #sign.
    def self.options(certificate:, key:, signer:, chain:, timestamp:, reason:, location:, contact:, signed_at:)
      raise ArgumentError, "certificate is #{certificate.class}: give an OpenSSL::X509::Certificate" unless certificate.is_a?(OpenSSL::X509::Certificate)
      raise ArgumentError, "give the certificate's key, or a signer for a key kept elsewhere, not both" unless key.nil? ^ signer.nil?
      if key
        raise ArgumentError, "key is #{key.class}: give the certificate's OpenSSL::PKey" unless key.is_a?(OpenSSL::PKey::PKey)
        raise ArgumentError, "key is not the certificate's private key" unless certificate.check_private_key(key)
      else
        raise ArgumentError, "signer is #{signer.class}: give a callable taking the digest and returning the signature" unless signer.respond_to?(:call)
      end
      raise ArgumentError, "chain: give an Array of OpenSSL::X509::Certificates" unless chain.is_a?(Array) && chain.all?(OpenSSL::X509::Certificate)
      raise ArgumentError, "signed_at is #{signed_at.inspect}: give a Time" unless signed_at.is_a?(Time)

      {certificate:, key:, signer:, chain:, timestamp: timestamp && Timestamp.new(timestamp), reason:, location:, contact:, signed_at:}
    end

    # The signature dictionary, its byte range and contents placeholders to fill once the file is written.
    def self.dictionary(signing)
      value = {Type: :Sig, Filter: :"Adobe.PPKLite", SubFilter: :"ETSI.CAdES.detached", ByteRange: BYTE_RANGE_PLACEHOLDER.dup,
               Contents: PDF::Core::ByteString.new("\0".b * SIGNATURE_BYTES), M: signing[:signed_at]}
      name = common_name(signing[:certificate])
      value[:Name] = text(name) if name
      value[:Reason] = text(signing[:reason]) if signing[:reason]
      value[:Location] = text(signing[:location]) if signing[:location]
      value[:ContactInfo] = text(signing[:contact]) if signing[:contact]
      value
    end

    # The box an appearance option describes: its page, its rectangle in the page's default space and its text size.
    def self.box(appearance)
      raise ArgumentError, "appearance is #{appearance.inspect}: give {page:, at: [x, y], width:, height:}" unless appearance.is_a?(Hash)

      unknown = appearance.keys - %i[page at width height size]
      raise ArgumentError, "unknown appearance option#{"s" if unknown.size > 1} #{unknown.map(&:inspect).join(", ")}" unless unknown.empty?

      page = appearance.fetch(:page, 1)
      x, y = appearance.fetch(:at) { raise ArgumentError, "appearance needs at: [x, y], its top left corner" }
      width = appearance.fetch(:width, 180)
      height = appearance.fetch(:height, 50)
      unless page.is_a?(Integer) && page.positive? && [x, y, width, height].all?(Numeric) && width.positive? && height.positive?
        raise ArgumentError, "appearance takes a page from 1, numbers for at:, and a width and height above 0"
      end

      {page:, rect: [x, y - height, x + width, y], width:, height:, size: appearance.fetch(:size, 8)}
    end

    # The signer, the time and what viewers show of the signature, one per line in the box. The box draws in Helvetica:
    # the signer's name loses its invisible formatting characters, so none splits a letter from its accent, and a letter
    # of it Helvetica cannot spell shows as a question mark, as the name is no text the caller chose. A run of spaces of
    # any width in it draws as one space, as the box draws it, so no-break spaces cannot set a fake field apart. The
    # signer's line holds within width as the block measures Windows-1252 text: see signer_line.
    def self.appearance_text(signing, width, &)
      name = signer_name(signing[:certificate], control: "?").gsub(/\p{Cf}/, "").gsub(/\p{Zs}+/, " ").unicode_normalize(:nfc)
      signer = name.encode(Encoding::Windows_1252, undef: :replace, replace: "?")
      lines = [signer_line(signer, width, &).encode(Encoding::UTF_8), signing[:signed_at].strftime("%Y-%m-%d %H:%M %z")]
      lines << "Reason: #{signing[:reason]}" if signing[:reason]
      lines << "Location: #{signing[:location]}" if signing[:location]
      lines.join("\n")
    end

    SIGNED_BY = "Signed by ".encode(Encoding::Windows_1252).freeze
    # Three dots rather than U+2026, which a document drawing "Helvetica" from a font family of its own would garble.
    ELLIPSIS = "...".encode(Encoding::Windows_1252).freeze
    private_constant :SIGNED_BY, :ELLIPSIS

    # "Signed by" and as much of the signer (Windows-1252) as fits within width, cut with an ellipsis, down to the
    # ellipsis alone: the name never wraps, so no word of a crafted name starts a line of its own, such as a fake
    # "Reason:", nor pushes the time, reason and location out of the box. A box too narrow for "Signed by ..." wraps
    # only those words.
    def self.signer_line(signer, width)
      line = SIGNED_BY + signer
      return line if yield(line) <= width

      cut = ->(length) { SIGNED_BY + signer[0, length].rstrip + ELLIPSIS }
      cut.call((0...signer.length).bsearch { |length| yield(cut.call(length + 1)) > width } || signer.length)
    end
    private_class_method :signer_line

    # The ASN.1 string types a name spells in more than a byte per letter, and how; OpenSSL gives their bytes as binary.
    WIDE_NAME_ENCODINGS = {OpenSSL::ASN1::BMPSTRING => Encoding::UTF_16BE, OpenSSL::ASN1::UNIVERSALSTRING => Encoding::UTF_32BE}.freeze
    private_constant :WIDE_NAME_ENCODINGS

    # What a name may not start or end with, the line breaks it may not hold, and the bidi embeddings, overrides and
    # isolates it may not hold: LRE, RLE, PDF, LRO, RLO, LRI, RLI, FSI and PDI.
    NAME_ENDS = /\A[\p{Cc}\p{Cf}\p{Z}\s]+|[\p{Cc}\p{Cf}\p{Z}\s]+\z/
    NAME_BREAKS = /[\p{Cc}\p{Zl}\p{Zp}]+/
    NAME_BIDI_CONTROLS = /[\u202A-\u202E\u2066-\u2069]/
    private_constant :NAME_ENDS, :NAME_BREAKS, :NAME_BIDI_CONTROLS

    # The certificate's common name as text, nil when it has none to show, so the subject stands in.
    def self.common_name(certificate, control: " ")
      _, value, type = certificate.subject.to_a.find { _1.first == "CN" }
      value && name_text(value, type, control)
    end

    # A name entry as composed (NFC) UTF-8 text on one line, nil when it shows nothing. Blanks, control and invisible
    # characters at either end go, so a CA's trailing NUL or leading BOM is not spoken; a run of control characters or
    # line separators inside it reads as `control`: a space where text is read, a question mark in the box, where a
    # space would let a line break in the name wrap into a line of its own. Bidi embeddings, overrides and isolates go
    # wherever they are, so none reorders the text around the name or is left unclosed by the trimming; other invisible
    # formatting characters inside it stay, as Persian and Indic names (ZWNJ) and mixed-direction ones (LRM) are
    # spelled with them.
    def self.name_text(value, type, control)
      name = decode_name(value, type).gsub(NAME_BIDI_CONTROLS, "").unicode_normalize(:nfc).gsub(NAME_ENDS, "")
      name.gsub(NAME_BREAKS, control) unless name.empty?
    end
    private_class_method :name_text

    # A name's bytes as UTF-8: a BMP or Universal string decoded as such, a byte it cannot spell replaced; any other type
    # read as UTF-8 when its bytes are, else as Windows-1252 (Latin-1 with œ, € and curly quotes), as CAs put either in
    # T61 and Printable strings.
    def self.decode_name(value, type)
      wide = WIDE_NAME_ENCODINGS[type]
      return value.force_encoding(wide).encode(Encoding::UTF_8, invalid: :replace, undef: :replace) if wide

      utf8 = value.force_encoding(Encoding::UTF_8)
      utf8.valid_encoding? ? utf8 : utf8.force_encoding(Encoding::Windows_1252).encode(Encoding::UTF_8, undef: :replace)
    end
    private_class_method :decode_name

    # The signer as the box draws it and a reader hears it: the common name, else the subject's entries that show
    # something, in RFC 2253 order, each read as the common name is, never as escaped bytes.
    def self.signer_name(certificate, control: " ")
      common_name(certificate, control:) ||
        certificate.subject.to_a.reverse.filter_map { |key, value, type| (text = name_text(value, type, control)) && "#{key}=#{text}" }.join(",").force_encoding(Encoding::UTF_8)
    end

    def self.text(text)
      text = text.to_s
      text.ascii_only? ? PDF::Core::LiteralString.new(text) : PDF::Core::ByteString.new("\xFE\xFF".b + text.encode(::Encoding::UTF_16BE).b)
    end

    def self.free_field_name(names)
      (1..).lazy.map { "Signature#{_1}" }.find { !names.include?(_1) }
    end

    # The signature dictionary object_number written in pdf from the byte from on, its byte range and its signature
    # filled in place: every byte but the signature's own is signed.
    def self.fill(pdf, object_number, signing, from: 0)
      object = pdf.index("\n#{object_number} 0 obj\n", from) || raise(Prawn::Errors::MalformedPDF, "the signature dictionary was not written")
      placeholder = PDF::Core.serialize(BYTE_RANGE_PLACEHOLDER)
      range_at = pdf.index(placeholder, object)
      contents_at = pdf.index("/Contents <", object) + "/Contents ".bytesize
      contents_end = contents_at + (2 * SIGNATURE_BYTES) + 2
      byte_range = [0, contents_at, contents_end, pdf.bytesize - contents_end]
      pdf[range_at, placeholder.bytesize] = fit_byte_range(byte_range, placeholder.bytesize)
      signed = pdf.byteslice(0, contents_at) + pdf.byteslice(contents_end, pdf.bytesize - contents_end)
      sign = signing[:signer] || ->(digest) { signing[:key].sign_raw("SHA256", digest) }
      der = Cms.new(certificate: signing[:certificate], chain: signing[:chain], sign:, timestamp: signing[:timestamp]).call(OpenSSL::Digest.digest("SHA256", signed))
      raise ArgumentError, "the signature takes #{der.bytesize} bytes, more than the #{SIGNATURE_BYTES} reserved: a shorter chain" if der.bytesize > SIGNATURE_BYTES

      pdf[contents_at + 1, der.bytesize * 2] = der.unpack1("H*")
      pdf
    end

    # The byte range as an array of the placeholder's width, padded with spaces before its bracket.
    def self.fit_byte_range(byte_range, width)
      text = "[#{byte_range.join(" ")}"
      raise ArgumentError, "the document is too large to sign: 10 GB at most" if text.bytesize >= width

      "#{text.ljust(width - 1)}]"
    end
    private_class_method :fit_byte_range

    private

    # The signature dictionary, its placeholders filled once the file is written, and its field on the first page.
    # A tagged document reads the field last, after content added since an earlier render too.
    def prepare_signature
      raise ArgumentError, "a document to sign needs a page" if pages.empty?

      signature = signature_reference
      if tagged?
        kids = @tagging.first.kids
        kids.push(kids.delete(@signature_form)) unless kids.last.equal?(@signature_form)
      end
      signature
    end

    def signature_reference
      @signature_reference ||= begin
        signing = @signing
        signature = ref!(Signing.dictionary(signing))
        box = signing[:appearance]
        raise ArgumentError, "appearance page is #{box[:page]}: the document has #{pages.size}" if box && box[:page] > pages.size

        signed_page = pages[(box ? box[:page] : 1) - 1]
        widget = ref!(Type: :Annot, Subtype: :Widget, FT: :Sig, T: PDF::Core::LiteralString.new(signature_field_name), V: signature,
          Rect: box ? box[:rect] : [0, 0, 0, 0], F: SIGNATURE_WIDGET_FLAGS, P: signed_page.dictionary)
        widget.data[:AP] = {N: signature_appearance(signing, box)} if box
        tooltip = signing[:tooltip] || ("Signature of #{Signing.signer_name(signing[:certificate])}" if tagged?)
        widget.data[:TU] = field_text(tooltip) if tooltip
        structure_annotation(@signature_form = Tagging::Element.new(:Form, @tagging.first), widget, signed_page) if tagged?
        (signed_page.dictionary.data[:Annots] ||= []) << widget
        form = (@root.data[:AcroForm] ||= ref!(Fields: [])).data
        (form[:Fields] ||= []) << widget
        form[:SigFlags] = SIGNATURES_EXIST_APPEND_ONLY
        signature
      end
    end

    # Signature1, or the first name after those of the form's fields.
    def signature_field_name
      fields = @root.data[:AcroForm]&.data&.fetch(:Fields, nil) || []
      names = fields.map { (_1.is_a?(PDF::Core::Reference) ? _1.data : _1)[:T].to_s }
      Signing.free_field_name(names)
    end

    # The byte range around the signature's hexadecimal string, then the signature of those bytes in its place.
    def sign_written(pdf)
      Signing.fill(pdf, @signature_reference.identifier, @signing)
    end
  end
end
