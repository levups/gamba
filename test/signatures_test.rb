# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbs"

# sig/gamba.rbs gives every method of both contracts a signature: generated from them, and valid RBS that names
# only constants Ruby defines.
class SignaturesTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def test_the_signatures_are_those_the_contracts_give
    output, status = Open3.capture2e(Gem.ruby, File.join(ROOT, "script/signatures.rb"), "--check")

    assert status.success?, output
  end

  def test_every_declaration_builds
    loader = RBS::EnvironmentLoader.new
    loader.add(path: Pathname(File.join(ROOT, "sig")))
    environment = RBS::Environment.from_loader(loader).resolve_type_names
    builder = RBS::DefinitionBuilder.new(env: environment)

    environment.class_decls.each_key do |name|
      next unless name.to_s.match?(/\A::(?:Gamba|Prawn|PDF)\b/)

      builder.build_instance(name)
      builder.build_singleton(name)
    end
    assert_includes environment.class_decls.keys.map(&:to_s), "::Prawn::Document"
  end
end
