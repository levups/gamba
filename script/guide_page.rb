# frozen_string_literal: true

require "cgi/escape"

# The Ruby samples of docs/guide.html, which test/guide_page_test.rb runs and script/guide_types.rb type-checks.
module GuidePage
  PATH = File.expand_path("../docs/guide.html", __dir__)
  CODE = %r{<pre><code class="language-ruby">(.*?)</code></pre>}m
  # Samples that need more than a Ruby process, keyed by their first line.
  NOT_RUN = {
    "# Gemfile" => "a Gemfile line",
    "def show" => "a Rails controller action, as test/rails/rails_test.rb renders one",
    "# app/views/invoices/show.pdf.rb" => "a Rails template, as test/rails/rails_test.rb renders one"
  }.freeze

  def self.samples
    File.read(PATH, encoding: Encoding::UTF_8).scan(CODE).map { |(html)| CGI.unescapeHTML(html.gsub(%r{</?span[^>]*>}, "")) }
  end
end
