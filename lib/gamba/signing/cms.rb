# frozen_string_literal: true

require "openssl"

module Gamba
  module Signing
    # A CAdES detached signature (ETSI EN 319 122-1) as PAdES baseline signatures hold it (ETSI EN 319 142-1): a CMS
    # SignedData (RFC 5652) over a digest given, its signed attributes naming the signer's certificate by its hash, and,
    # for B-T, an RFC 3161 timestamp of the signature as an unsigned attribute.
    class Cms
      OID_DATA = "1.2.840.113549.1.7.1"
      OID_SIGNED_DATA = "1.2.840.113549.1.7.2"
      OID_CONTENT_TYPE = "1.2.840.113549.1.9.3"
      OID_MESSAGE_DIGEST = "1.2.840.113549.1.9.4"
      OID_SIGNING_CERTIFICATE_V2 = "1.2.840.113549.1.9.16.2.47"
      OID_SIGNATURE_TIMESTAMP = "1.2.840.113549.1.9.16.2.14"
      OID_SHA256 = "2.16.840.1.101.3.4.2.1"
      OID_RSA_SHA256 = "1.2.840.113549.1.1.11"
      OID_ECDSA_SHA256 = "1.2.840.10045.4.3.2"

      # certificate: the signer's; chain: the certificates to include beside it; sign: a callable taking the SHA-256
      # digest of the signed attributes and returning the signature value, raw bytes; timestamp: a callable taking the
      # SHA-256 digest of that signature and returning an RFC 3161 timestamp token, DER, or nil for none.
      def initialize(certificate:, chain:, sign:, timestamp: nil)
        @certificate = certificate
        @chain = chain
        @sign = sign
        @timestamp = timestamp
      end

      # The DER of the signature of the bytes whose SHA-256 digest is given.
      def call(content_digest)
        attributes = signed_attributes(content_digest)
        signature = @sign.call(OpenSSL::Digest.digest("SHA256", set(attributes).to_der))
        raise ArgumentError, "the signer returned #{signature.class}: give the signature's bytes, a String" unless signature.is_a?(String)

        signer_info = [integer(1), issuer_and_serial, algorithm(OID_SHA256),
          OpenSSL::ASN1::ASN1Data.new(sorted(attributes), 0, :CONTEXT_SPECIFIC), algorithm(signature_algorithm), octets(signature)]
        if @timestamp && (token = @timestamp.call(OpenSSL::Digest.digest("SHA256", signature)))
          token_value = OpenSSL::ASN1.decode(token)
          signer_info << OpenSSL::ASN1::ASN1Data.new([attribute(OID_SIGNATURE_TIMESTAMP, token_value)], 1, :CONTEXT_SPECIFIC)
        end
        certificates = [@certificate, *@chain].map(&:to_der)
        certificates.uniq!
        signed_data = OpenSSL::ASN1::Sequence.new([
          integer(1), set([algorithm(OID_SHA256)]), OpenSSL::ASN1::Sequence.new([oid(OID_DATA)]),
          OpenSSL::ASN1::ASN1Data.new(certificates.map { OpenSSL::ASN1.decode(_1) }, 0, :CONTEXT_SPECIFIC),
          set([OpenSSL::ASN1::Sequence.new(signer_info)])
        ])
        OpenSSL::ASN1::Sequence.new([oid(OID_SIGNED_DATA), OpenSSL::ASN1::ASN1Data.new([signed_data], 0, :CONTEXT_SPECIFIC)]).to_der
      end

      private

      # The content type, the digest of the signed bytes, and the signer's certificate by its SHA-256 hash, which PAdES
      # requires; no signing time, which PAdES leaves to the signature dictionary's M.
      def signed_attributes(content_digest)
        certificate_id = OpenSSL::ASN1::Sequence.new([octets(OpenSSL::Digest.digest("SHA256", @certificate.to_der))])
        [attribute(OID_CONTENT_TYPE, oid(OID_DATA)), attribute(OID_MESSAGE_DIGEST, octets(content_digest)),
          attribute(OID_SIGNING_CERTIFICATE_V2, OpenSSL::ASN1::Sequence.new([OpenSSL::ASN1::Sequence.new([certificate_id])]))]
      end

      def signature_algorithm
        case @certificate.public_key
        when OpenSSL::PKey::RSA then OID_RSA_SHA256
        when OpenSSL::PKey::EC then OID_ECDSA_SHA256
        else raise ArgumentError, "Gamba signs with RSA and ECDSA keys, not #{@certificate.public_key.class}"
        end
      end

      def issuer_and_serial
        OpenSSL::ASN1::Sequence.new([OpenSSL::ASN1.decode(@certificate.issuer.to_der), integer(@certificate.serial)])
      end

      def attribute(type, value)
        OpenSSL::ASN1::Sequence.new([oid(type), set([value])])
      end

      def algorithm(identifier)
        OpenSSL::ASN1::Sequence.new([oid(identifier), OpenSSL::ASN1::Null.new(nil)].first((identifier == OID_ECDSA_SHA256) ? 1 : 2))
      end

      # DER sorts the elements of a SET OF by their encodings.
      def set(values)
        OpenSSL::ASN1::Set.new(sorted(values))
      end

      def sorted(values)
        values.sort_by(&:to_der)
      end

      def oid(identifier) = OpenSSL::ASN1::ObjectId.new(identifier)

      def integer(value) = OpenSSL::ASN1::Integer.new(value)

      def octets(bytes) = OpenSSL::ASN1::OctetString.new(bytes)
    end
  end
end
