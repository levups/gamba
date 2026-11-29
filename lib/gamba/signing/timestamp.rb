# frozen_string_literal: true

require "openssl"
require "securerandom"

module Gamba
  module Signing
    # An RFC 3161 timestamp of a digest, from the authority a URL names, or through a callable the application gives:
    # it takes the request's DER and returns the response's.
    class Timestamp
      CONTENT_TYPE = "application/timestamp-query"
      TIMEOUT_SECONDS = 30

      def initialize(authority)
        unless authority.is_a?(String) || authority.respond_to?(:call)
          raise ArgumentError, "timestamp is #{authority.inspect}: give the authority's URL, or a callable taking the request's DER and returning the response's"
        end

        @authority = authority
      end

      # The timestamp token's DER, after checking the authority granted it for this digest and this request.
      def call(digest)
        request = OpenSSL::Timestamp::Request.new
        request.algorithm = "SHA256"
        request.message_imprint = digest
        request.nonce = SecureRandom.random_number(1 << 64)
        request.cert_requested = true
        answer = @authority.is_a?(String) ? post(request.to_der) : @authority.call(request.to_der)
        response = OpenSSL::Timestamp::Response.new(answer.to_s.b)
        unless [OpenSSL::Timestamp::Response::GRANTED, OpenSSL::Timestamp::Response::GRANTED_WITH_MODS].include?(response.status)
          raise ArgumentError, "the timestamp authority refused: #{Array(response.status_text).join(", ").then { _1.empty? ? "status #{response.status}" : _1 }}"
        end

        info = response.token_info
        raise ArgumentError, "the timestamp authority stamped another digest" unless info.message_imprint == digest && info.algorithm.match?(/sha256/i)
        raise ArgumentError, "the timestamp authority answered another request" unless info.nonce == request.nonce

        response.token.to_der
      rescue OpenSSL::Timestamp::TimestampError, OpenSSL::ASN1::ASN1Error => error
        raise ArgumentError, "the timestamp authority's answer is not an RFC 3161 response (#{error.message})"
      end

      private

      def post(body)
        require "net/http"
        uri = URI(@authority)
        raise ArgumentError, "timestamp is #{@authority.inspect}: give an http or https URL" unless uri.is_a?(URI::HTTP)

        response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS) do |http|
          http.post(uri.request_uri, body, "Content-Type" => CONTENT_TYPE)
        end
        raise ArgumentError, "the timestamp authority answered HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

        response.body
      end
    end
  end
end
