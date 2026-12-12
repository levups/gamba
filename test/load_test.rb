# frozen_string_literal: true

require_relative "test_helper"
require "open3"

# require "gamba" loads Gamba alone, under its own names; require "gamba/prawn" gives it Prawn's. Each case runs in a
# process of its own, since a process that has loaded Prawn's names keeps them.
class LoadTest < Minitest::Test
  LIB = File.expand_path("../lib", __dir__)

  # What the code prints: warnings a Ruby writes to standard error, TruffleRuby's among them, are not compared.
  def ruby(code)
    output, errors, status = Open3.capture3(RbConfig.ruby, "-I", LIB, "-e", code)
    assert status.success?, errors
    output
  end

  def test_gamba_alone_leaves_prawn_and_pdf_undefined
    assert_equal "nil nil Gamba::Prawn::Document true", ruby(<<~RUBY)
      require "gamba"
      Gamba.document { |document| document.text "Hello" }.to_s
      Gamba::Prawn::Document.new { svg %(<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>); table [%w[a b]] }.render
      print defined?(::Prawn).inspect, " ", defined?(::PDF).inspect, " ", Gamba::Prawn::Document.name, " ", Gamba::Prawn::VERSION == "2.5.0"
    RUBY
  end

  # The gemspec does not list matrix: nothing in SVG, gradients and patterns included, may load it.
  def test_svg_draws_without_the_matrix_gem
    assert_equal "nil", ruby(<<~RUBY)
      require "gamba"
      Gamba.eager_load!
      Gamba::Prawn::Document.new do
        svg <<~SVG
          <svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">
            <linearGradient id="g" spreadMethod="reflect" x2="0.3"><stop offset="0" stop-color="red"/><stop offset="1" stop-color="blue"/></linearGradient>
            <pattern id="p" width="4" height="4" patternUnits="userSpaceOnUse" patternTransform="rotate(30)"><rect width="2" height="2"/></pattern>
            <rect width="20" height="20" fill="url(#g)" transform="skewX(10)"/><rect x="20" width="20" height="20" fill="url(#p)"/>
          </svg>
        SVG
      end.render
      print defined?(::Matrix).inspect
    RUBY
  end

  # The first native call of a process may be a gamba block in Prawn code, debug on or off.
  def test_a_gamba_block_is_the_first_native_call_under_either_require
    ["gamba", "gamba/prawn"].each do |feature|
      assert_equal "ok", ruby(<<~RUBY)
        require #{feature.inspect}
        Gamba::Prawn::Document.new
        Gamba::Layout::Stack # still autoloaded once a Prawn document is made
        Gamba::Prawn::Document.new { gamba { _1.text "Alice" } }.render
        Gamba::Prawn::Document.new { gamba(debug: true) { _1.text "Bob" } }.render
        print "ok"
      RUBY
    end
  end

  def test_gamba_prawn_gives_prawn_names_to_the_same_modules
    assert_equal "Prawn::Document Prawn::Errors::UnknownFont true true 2.5.0", ruby(<<~RUBY)
      require "gamba/prawn"
      Prawn::Document.new { svg %(<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>); table [%w[a b]] }.render
      print Prawn::Document.name, " ", Prawn::Errors::UnknownFont.name, " ", Gamba::Prawn.equal?(Prawn), " ", Gamba::PDF::Core.equal?(PDF::Core), " ", Prawn::VERSION
    RUBY
  end

  def test_gamba_prawn_after_gamba_aliases_the_names
    assert_equal "Gamba::Prawn::Document true true", ruby(<<~RUBY)
      require "gamba"
      require "gamba/prawn"
      print Prawn::Document.name, " ", Prawn.equal?(Gamba::Prawn), " ", PDF.equal?(Gamba::PDF)
    RUBY
  end

  def test_gamba_prawn_after_another_pdf_namespace_adds_core_to_it
    assert_equal "true true", ruby(<<~RUBY)
      module PDF
        class Reader
        end
      end
      require "gamba"
      require "gamba/prawn"
      print PDF::Core.equal?(Gamba::PDF::Core), " ", PDF::Reader.is_a?(Class)
    RUBY
  end

  def test_gamba_alone_loads_next_to_another_prawn
    assert_equal "Prawn true", ruby(<<~RUBY)
      module Prawn
        class Document
        end
      end
      require "gamba"
      print Prawn::Document.name.split("::").first, " ", !Gamba::Prawn.equal?(Prawn)
    RUBY
  end

  def test_gamba_prawn_refuses_another_prawn
    output, status = Open3.capture2e(RbConfig.ruby, "-I", LIB, "-e", 'module Prawn; end; require "gamba/prawn"')

    refute status.success?
    assert_includes output, "the prawn gem in your bundle holds"
  end
end
