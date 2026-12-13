# frozen_string_literal: true

require "net/http"

module Gamba
  module Prawn::SVG::Loaders
    class Web
      def from_url(url)
        uri = build_uri(url)

        perform_request(uri) if uri && %w[http https].include?(uri.scheme)
      end

      private

      def build_uri(url)
        URI(url)
      rescue URI::InvalidURIError
      end

      def perform_request(uri)
        Net::HTTP.get(uri)
      rescue => e
        raise Prawn::SVG::UrlLoader::Error, e.message
      end
    end
  end
end
