# frozen_string_literal: true

require_relative "test_helper"

class GemspecTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def test_every_license_file_ships_with_the_gem
    shipped = Dir.chdir(ROOT) { Gem::Specification.load("gamba.gemspec").files }
    license_files = Dir.children(ROOT).grep(/\A(LICENSE|COPYING|GPL)/)

    assert_empty license_files - shipped
  end

  # SVG parses its own CSS and multiplies its own matrices: only REXML, which reads the SVG, is left.
  def test_runtime_dependencies_are_the_ones_svg_needs
    dependencies = Dir.chdir(ROOT) { Gem::Specification.load("gamba.gemspec").runtime_dependencies.map(&:name) }

    assert_equal %w[rexml], dependencies
  end
end
