# frozen_string_literal: true

module Gamba
  module Prawn::SVG::Attributes
  end
end

%w[transform opacity clip_path mask stroke space].each do |name|
  require "gamba/svg/attributes/#{name}"
end
