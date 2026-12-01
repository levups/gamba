# frozen_string_literal: true

source "https://rubygems.org"

gemspec

group :development, :test do
  gem "brotli", platforms: :mri, require: false # WOFF 2 fonts need it, and Gamba leaves it optional; JRuby cannot build it
  gem "minitest"
  gem "railties" # test/rails boots an application on it
  gem "rake"
  gem "rbs", require: false # test/signatures_test.rb validates sig/gamba.rbs
  gem "rspec-core" # test/testing_test.rb runs Gamba's matchers in RSpec
  gem "rspec-expectations"
  gem "rubocop-performance", require: false
  gem "standard", require: false
  gem "vernier", platforms: :mri # a C extension JRuby cannot build
end

group :development do
  gem "rouge", "5.1.0" # pinned: docs:highlight:check compares its output with the committed pages
  gem "nokogiri", "1.19.7" # pinned: docs:llms:check compares its output with the committed files
end
