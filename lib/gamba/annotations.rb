# frozen_string_literal: true

module Gamba
  module PDF::Core
    module Annotations
      # A tagged document takes only the links of a text's words, each in the structure tree with its words.
      def annotate(options)
        options = options.merge(Type: :Annot)
        options[:F] ||= Gamba::PdfA::PRINT_FLAG if pdf_a?
        options[:Dest] = PDF::Core::LiteralString.new(options[:Dest]) if options[:Dest].is_a?(String)
        tag_annotation(options) { add_annotation(options) }
        options
      end

      def text_annotation(rect, contents, options = {})
        annotate(options.merge(Subtype: :Text, Rect: rect, Contents: contents))
      end

      def link_annotation(rect, options = {})
        annotate(options.merge(Subtype: :Link, Rect: rect))
      end

      private

      def add_annotation(options)
        ref!(options).tap { (page.dictionary.data[:Annots] ||= []) << _1 }
      end
    end
  end
end
