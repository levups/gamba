# frozen_string_literal: true

# Errors Prawn raises from PDF::Core keep that name: apps rescue them by it.
module Gamba
  module PDF
    module Core
      module Errors
        EmptyGraphicStateStack = Class.new(StandardError)
        FailedObjectConversion = Class.new(StandardError)
        InvalidPageLayout = Class.new(StandardError)
      end
    end
  end
end

module Gamba
  module Prawn
    module Errors
      EmptyGraphicStateStack = PDF::Core::Errors::EmptyGraphicStateStack
      FailedObjectConversion = PDF::Core::Errors::FailedObjectConversion
      InvalidPageLayout = PDF::Core::Errors::InvalidPageLayout
      BlockRequired = Class.new(StandardError)
      CannotFit = Class.new(StandardError)
      CannotGroup = Class.new(StandardError)
      EncryptedPDF = Class.new(StandardError)
      IncompatibleStringEncoding = Class.new(StandardError)
      InvalidGraphicsPath = Class.new(StandardError)
      InvalidJoinStyle = Class.new(StandardError)
      InvalidName = Class.new(StandardError)
      InvalidTableSpan = Class.new(StandardError)
      MalformedPDF = Class.new(StandardError)
      NameTaken = Class.new(StandardError)
      NotOnPage = Class.new(StandardError)
      # A document written as it is built (Gamba.document(to:)) cannot go back to a page it has written.
      PageWritten = Class.new(StandardError)
      RequiredOption = Class.new(StandardError)
      UndefinedObjectName = Class.new(StandardError)
      UnknownFont = Class.new(StandardError)
      UnknownOption = Class.new(StandardError)
      UnknownOutlineTitle = Class.new(StandardError)
      UnrecognizedTableContent = Class.new(StandardError)
      UnsupportedImageType = Class.new(StandardError)

      # For text holding bytes its own encoding cannot read, such as truncated UTF-8.
      def self.invalid_text(text)
        invalid_bytes = text.each_char.find { |character| !character.valid_encoding? }
        IncompatibleStringEncoding.new("Your document includes text that is not valid #{text.encoding}: " \
          "#{invalid_bytes.inspect} is not a character in it. Fix the encoding where the text comes from, " \
          "or remove such bytes with String#scrub.")
      end
    end
  end
end

module Gamba
  # Error messages name the closest valid name, in the wording Ruby's own errors use.
  module Suggestion
    # " (did you mean …?)" for a name close to one of the candidates, or nothing.
    def self.for(name, candidates)
      # DidYouMean compares UTF-8 text: a name in another encoding, or broken, is close to none.
      text = name.to_s.dup.force_encoding(Encoding::UTF_8)
      return "" unless text.valid_encoding?

      require "did_you_mean"
      names_by_text = candidates.to_h { [_1.to_s, _1] }
      # The right name in the wrong type, "center" for :center: no other name is closer.
      same_name = names_by_text[name.to_s]
      return " (did you mean #{same_name.inspect}?)" if same_name && same_name != name

      closest = DidYouMean::SpellChecker.new(dictionary: names_by_text.keys).correct(text).first
      closest ? " (did you mean #{names_by_text.fetch(closest).inspect}?)" : ""
    end
  end
end
