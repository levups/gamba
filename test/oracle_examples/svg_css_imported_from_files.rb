# frozen_string_literal: true

# prawn-svg's @import sample with its stylesheets readable: imported, nested and inline rules all apply.
svg File.read("#{CACHE_DIRECTORY}/prawn-svg/spec/sample_svg/css_import.svg"),
  width: bounds.width, enable_file_requests_with_root: "#{CACHE_DIRECTORY}/prawn-svg/spec"
