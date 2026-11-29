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
    def sign(certificate:, key: nil, signer: nil, chain: [], timestamp: nil, reason: nil, location: nil, contact: nil, signed_at: Time.now, appearance: nil)
      raise ArgumentError, "certificate is #{certificate.class}: give an OpenSSL::X509::Certificate" unless certificate.is_a?(OpenSSL::X509::Certificate)
      raise ArgumentError, "give the certificate's key, or a signer for a key kept elsewhere, not both" unless key.nil? ^ signer.nil?
      if key
        raise ArgumentError, "key is #{key.class}: give the certificate's OpenSSL::PKey" unless key.is_a?(OpenSSL::PKey::PKey)
        raise ArgumentError, "key is not the certificate's private key" unless certificate.check_private_key(key)
      else
        raise ArgumentError, "signer is #{signer.class}: give a callable taking the digest and returning the signature" unless signer.respond_to?(:call)
      end
      timestamp &&= Timestamp.new(timestamp)
      raise ArgumentError, "chain: give an Array of OpenSSL::X509::Certificates" unless chain.is_a?(Array) && chain.all?(OpenSSL::X509::Certificate)
      raise ArgumentError, "signed_at is #{signed_at.inspect}: give a Time" unless signed_at.is_a?(Time)
      raise ArgumentError, "Gamba does not sign encrypted documents yet: sign it, or encrypt it, not both" if @encryption
      raise tagging_violation, "#{tagging_standard} tags signature fields as Form elements, which Gamba does not do yet" if tagged?

      @signing = {certificate:, key:, signer:, chain:, timestamp:, reason:, location:, contact:, signed_at:, appearance: appearance && signature_box(appearance)}
      self
    end

    private

    # The signature dictionary, its placeholders filled once the file is written, and its field on the first page.
    def prepare_signature
      raise ArgumentError, "Gamba does not sign encrypted documents yet: sign it, or encrypt it, not both" if @encryption
      raise ArgumentError, "a document to sign needs a page" if pages.empty?

      @signature_reference ||= begin
        signing = @signing
        value = {Type: :Sig, Filter: :"Adobe.PPKLite", SubFilter: :"ETSI.CAdES.detached", ByteRange: BYTE_RANGE_PLACEHOLDER.dup,
                 Contents: PDF::Core::ByteString.new("\0".b * SIGNATURE_BYTES), M: signing[:signed_at]}
        common_name = signing[:certificate].subject.to_a.find { _1.first == "CN" }&.at(1)
        value[:Name] = signature_text(common_name) if common_name
        value[:Reason] = signature_text(signing[:reason]) if signing[:reason]
        value[:Location] = signature_text(signing[:location]) if signing[:location]
        value[:ContactInfo] = signature_text(signing[:contact]) if signing[:contact]
        signature = ref!(value)
        box = signing[:appearance]
        raise ArgumentError, "appearance page is #{box[:page]}: the document has #{pages.size}" if box && box[:page] > pages.size

        first_page = pages[(box ? box[:page] : 1) - 1].dictionary
        widget = ref!(Type: :Annot, Subtype: :Widget, FT: :Sig, T: PDF::Core::LiteralString.new("Signature1"), V: signature,
          Rect: box ? box[:rect] : [0, 0, 0, 0], F: SIGNATURE_WIDGET_FLAGS, P: first_page)
        widget.data[:AP] = {N: signature_appearance(box, common_name)} if box
        (first_page.data[:Annots] ||= []) << widget
        form = (@root.data[:AcroForm] ||= ref!(Fields: [])).data
        (form[:Fields] ||= []) << widget
        form[:SigFlags] = SIGNATURES_EXIST_APPEND_ONLY
        signature
      end
    end

    # The box an appearance option describes, checked when sign is called.
    def signature_box(appearance)
      raise ArgumentError, "appearance is #{appearance.inspect}: give {page:, at: [x, y], width:, height:}" unless appearance.is_a?(Hash)

      unknown = appearance.keys - %i[page at width height size]
      raise ArgumentError, "unknown appearance option#{"s" if unknown.size > 1} #{unknown.map(&:inspect).join(", ")}" unless unknown.empty?
      raise Prawn::Errors::PdfAViolation, "PDF/A embeds every font, and a visible signature draws in Helvetica: sign without appearance" if pdf_a?

      page = appearance.fetch(:page, 1)
      x, y = appearance.fetch(:at) { raise ArgumentError, "appearance needs at: [x, y], its top left corner" }
      width = appearance.fetch(:width, 180)
      height = appearance.fetch(:height, 50)
      unless page.is_a?(Integer) && page.positive? && [x, y, width, height].all?(Numeric) && width.positive? && height.positive?
        raise ArgumentError, "appearance takes a page from 1, numbers for at:, and a width and height above 0"
      end

      {page:, rect: [x, y - height, x + width, y], width:, height:, size: appearance.fetch(:size, 8)}
    end

    # The signer, the time and what viewers show of the signature, one per line in the box.
    def signature_appearance(box, common_name)
      signing = @signing
      lines = ["Signed by #{common_name || signing[:certificate].subject}", signing[:signed_at].strftime("%Y-%m-%d %H:%M %z")]
      lines << "Reason: #{signing[:reason]}" if signing[:reason]
      lines << "Location: #{signing[:location]}" if signing[:location]
      text_field_appearance(lines.join("\n"), box[:width], box[:height], box[:size], multiline: true)
    end

    def signature_text(text)
      text = text.to_s
      text.ascii_only? ? PDF::Core::LiteralString.new(text) : PDF::Core::ByteString.new("\xFE\xFF".b + text.encode(::Encoding::UTF_16BE).b)
    end

    # The byte range around the signature's hexadecimal string, then the signature of those bytes in its place.
    def sign_written(pdf)
      object = pdf.index("\n#{@signature_reference.identifier} 0 obj\n") || raise(Prawn::Errors::MalformedPDF, "the signature dictionary was not written")
      placeholder = PDF::Core.serialize(BYTE_RANGE_PLACEHOLDER)
      range_at = pdf.index(placeholder, object)
      contents_at = pdf.index("/Contents <", object) + "/Contents ".bytesize
      contents_end = contents_at + (2 * SIGNATURE_BYTES) + 2
      byte_range = [0, contents_at, contents_end, pdf.bytesize - contents_end]
      pdf[range_at, placeholder.bytesize] = fit_byte_range(byte_range, placeholder.bytesize)
      signed = pdf.byteslice(0, contents_at) + pdf.byteslice(contents_end, pdf.bytesize - contents_end)
      signing = @signing
      sign = signing[:signer] || ->(digest) { signing[:key].sign_raw("SHA256", digest) }
      der = Cms.new(certificate: signing[:certificate], chain: signing[:chain], sign:, timestamp: signing[:timestamp]).call(OpenSSL::Digest.digest("SHA256", signed))
      raise ArgumentError, "the signature takes #{der.bytesize} bytes, more than the #{SIGNATURE_BYTES} reserved: a shorter chain" if der.bytesize > SIGNATURE_BYTES

      pdf[contents_at + 1, der.bytesize * 2] = der.unpack1("H*")
      pdf
    end

    # The byte range as an array of the placeholder's width, padded with spaces before its bracket.
    def fit_byte_range(byte_range, width)
      text = "[#{byte_range.join(" ")}"
      raise ArgumentError, "the document is too large to sign: 10 GB at most" if text.bytesize >= width

      "#{text.ljust(width - 1)}]"
    end
  end
end
