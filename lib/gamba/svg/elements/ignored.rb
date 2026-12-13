# frozen_string_literal: true

module Gamba
  class Prawn::SVG::Elements::Ignored < Prawn::SVG::Elements::Base
    def parse
      raise SkipElementQuietly
    end
  end
end
