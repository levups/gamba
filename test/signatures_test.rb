# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbs"
require "gamba/prawn"

# sig/gamba.rbs gives every method of both contracts a signature: generated from them, and valid RBS that names
# only constants Ruby defines. Gamba's own API is typed, with the options its code accepts.
class SignaturesTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  TYPED = {"Gamba" => :singleton, "Gamba::Document" => :instance, "Gamba::Layout::Container" => :instance, "Gamba::Layout::Canvas" => :instance}.freeze

  def test_the_signatures_are_those_the_contracts_give
    output, status = Open3.capture2e(Gem.ruby, File.join(ROOT, "script/signatures.rb"), "--check")

    assert status.success?, output
  end

  def test_every_declaration_builds
    environment.class_decls.each_key do |name|
      next unless name.to_s.match?(/\A::(?:Gamba|Prawn|PDF)\b/)

      assert Object.const_defined?(name.to_s), "#{name} is not defined"
      builder.build_instance(name)
      builder.build_singleton(name)
    end
    assert_includes environment.class_decls.keys.map(&:to_s), "::Prawn::Document"
  end

  def test_the_native_api_is_typed
    TYPED.each do |class_name, kind|
      definition = definition(class_name, kind)
      untyped = definition.methods.select { |_, method| method.implemented_in&.to_s == "::#{class_name}" && method.method_types.any? { untyped?(_1.type) } }

      assert_empty untyped.keys, "type them in test/contract/gamba.rbs"
    end
  end

  def test_the_options_typed_are_those_the_code_accepts
    layout = Gamba::Layout
    text = Gamba::Document::TEXT_ATTRIBUTES
    {
      ["Gamba", :singleton, :document] => Gamba::Document::OPTIONS,
      ["Gamba::Document", :instance, :text] => [:style, *text],
      ["Gamba::Document", :instance, :text_width] => [:style, *text],
      ["Gamba::Document", :instance, :style] => text,
      ["Gamba::Layout::Container", :instance, :text] => [:style, :width, :grow, *text],
      ["Gamba::Document", :instance, :table] => layout::Table::OPTIONS,
      ["Gamba::Document", :instance, :image] => layout::Image::OPTIONS,
      ["Gamba::Document", :instance, :pdf_page] => [:page, *layout::Image::OPTIONS],
      ["Gamba::Document", :instance, :svg] => layout::Svg::OPTIONS,
      ["Gamba::Document", :instance, :barcode] => layout::Barcode::OPTIONS,
      ["Gamba::Document", :instance, :qr_code] => [:level, *layout::MatrixCode::OPTIONS],
      ["Gamba::Document", :instance, :data_matrix] => layout::MatrixCode::OPTIONS,
      ["Gamba::Document", :instance, :stack] => layout::Stack::OPTIONS,
      ["Gamba::Document", :instance, :row] => layout::Row::OPTIONS,
      ["Gamba::Document", :instance, :grid] => layout::Grid::OPTIONS,
      ["Gamba::Document", :instance, :columns] => layout::Columns::OPTIONS,
      ["Gamba::Document", :instance, :text_field] => layout::TextField::OPTIONS,
      ["Gamba::Document", :instance, :choice_field] => [:options, *layout::ChoiceField::OPTIONS],
      ["Gamba::Document", :instance, :check_box] => layout::CheckBox::OPTIONS,
      ["Gamba::Document", :instance, :radio_button] => [:value, *layout::RadioButton::OPTIONS],
      ["Gamba::Layout::Canvas", :instance, :line] => layout::Canvas::STROKE_OPTIONS,
      ["Gamba::Layout::Canvas", :instance, :rectangle] => layout::Canvas::STROKE_OPTIONS
    }.each do |(class_name, kind, method_name), accepted|
      function = definition(class_name, kind).methods.fetch(method_name).method_types.first.type

      assert_equal accepted.sort, (function.required_keywords.keys + function.optional_keywords.keys).sort, "#{class_name} #{method_name}"
    end
  end

  private

  # A parameter or the result left untyped; inside a type, such as Hash[Symbol, untyped], it is a choice.
  def untyped?(function)
    parameters = function.required_positionals + function.optional_positionals + function.trailing_positionals +
      [function.rest_positionals, function.rest_keywords].compact + function.required_keywords.values + function.optional_keywords.values
    [function.return_type, *parameters.map(&:type)].any?(RBS::Types::Bases::Any)
  end

  def environment
    @environment ||= begin
      loader = RBS::EnvironmentLoader.new
      loader.add(path: Pathname(File.join(ROOT, "sig")))
      YAML.load_file(File.join(ROOT, "sig/manifest.yaml")).fetch("dependencies").each { loader.add(library: _1.fetch("name")) }
      RBS::Environment.from_loader(loader).resolve_type_names
    end
  end

  def builder
    @builder ||= RBS::DefinitionBuilder.new(env: environment)
  end

  def definition(class_name, kind)
    name = RBS::TypeName.parse("::#{class_name}")
    (kind == :singleton) ? builder.build_singleton(name) : builder.build_instance(name)
  end
end
