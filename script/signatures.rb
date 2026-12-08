# frozen_string_literal: true

# Writes sig/gamba.rbs: an RBS signature for every method of the two contracts, test/contract/prawn-2.5.0.yml (Prawn's
# API) and test/contract/gamba.yml (Gamba's own), with their parameters' names and kinds. A method typed in
# test/contract/gamba.rbs, under the module that defines it in Ruby, takes that type, once checked against the
# contract's parameters; the others are untyped.
#   bundle exec ruby script/signatures.rb [--check]

require_relative "../lib/gamba/prawn"
require "rbs"
require "yaml"

ROOT = File.expand_path("..", __dir__)
OUTPUT = File.join(ROOT, "sig/gamba.rbs")
CONTRACTS = %w[test/contract/prawn-2.5.0.yml test/contract/gamba.yml].freeze
TYPES = File.join(ROOT, "test/contract/gamba.rbs")
# Words RBS reads as its own, which a positional parameter cannot be named.
RESERVED = %w[alias attr_accessor attr_reader attr_writer bool bot class def end extend false include instance interface
  module nil out prepend private public self singleton super top true type unchecked untyped void use as].freeze

def parameter(entry)
  kind, name = entry.split(" ", 2)
  plain = name if name&.match?(/\A[a-z_][A-Za-z0-9_]*\z/) && !RESERVED.include?(name)
  case kind
  when "req" then ["untyped", plain].compact.join(" ")
  when "opt" then "?#{["untyped", plain].compact.join(" ")}"
  when "rest" then "*#{["untyped", plain].compact.join(" ")}"
  when "keyreq" then "#{name}: untyped"
  when "key" then "?#{name}: untyped"
  when "keyrest" then "**#{["untyped", plain].compact.join(" ")}"
  when "nokey" then nil
  when "block" then :block
  else raise "unknown parameter kind #{kind.inspect}"
  end
end

def method_name(name)
  bare = name.delete_prefix("#").delete_prefix(".")
  bare = "`#{bare}`" unless bare.match?(/\A[a-z_][A-Za-z0-9_]*[?!=]?\z/) || bare.match?(/\A(?:\[\]=?|[-+*\/%<>=!~^&|]+)\z/)
  "#{"self." if name.start_with?(".")}#{bare}"
end

def method_signature(name, entries, typed)
  return "def #{method_name(name)}: #{typed.overloads.map { _1.method_type.to_s }.join(" | ")}" if typed

  parameters = entries.filter_map { parameter(_1) }
  block = parameters.delete(:block) ? " ?{ (*untyped) -> untyped }" : ""
  "def #{method_name(name)}: (#{parameters.join(", ")})#{block} -> untyped"
end

# A type takes the parameters Ruby gives the method: the same positional ones, every keyword by its name, a block
# when the method names one. It may list the keywords **options takes, and a block the method yields to.
def check_type(label, member, entries)
  names_by_kind = entries.map { _1.split(" ", 2) }.group_by(&:first).transform_values { |pairs| pairs.map { _1.last&.to_sym } }
  keyrest = names_by_kind.key?("keyrest")
  member.overloads.each do |overload|
    function = overload.method_type.type
    required, optional = function.required_keywords.keys, function.optional_keywords.keys
    problems = []
    problems << "required positional parameters" unless function.required_positionals.size == names_by_kind.fetch("req", []).size && function.trailing_positionals.empty?
    problems << "optional positional parameters" unless function.optional_positionals.size == names_by_kind.fetch("opt", []).size
    problems << "rest parameter" unless function.rest_positionals.nil? == !names_by_kind.key?("rest")
    problems << "required keywords" if keywords_differ?(names_by_kind.fetch("keyreq", []), required, keyrest)
    problems << "optional keywords" if keywords_differ?(names_by_kind.fetch("key", []), optional, keyrest)
    problems << "keyword rest" if function.rest_keywords && !keyrest
    problems << "block" if names_by_kind.key?("block") && !overload.method_type.block
    raise "#{TYPES}: #{label} differs from the contract's #{entries.inspect} in its #{problems.join(", ")}" unless problems.empty?
  end
end

# Every keyword the method names is typed, and **options alone lets the type list more.
def keywords_differ?(named, typed, keyrest)
  !(named - typed).empty? || (!keyrest && !(typed - named).empty?)
end

# The declarations of test/contract/gamba.rbs, their type names made absolute so they read the same anywhere.
def type_declarations
  buffer = RBS::Buffer.new(name: Pathname(TYPES), content: File.read(TYPES))
  _, directives, declarations = RBS::Parser.parse_signature(buffer)
  environment = RBS::Environment.from_loader(RBS::EnvironmentLoader.new)
  environment.add_source(RBS::Source::RBS.new(buffer, directives, declarations))
  environment.resolve_type_names.each_rbs_source.find { _1.buffer.name == Pathname(TYPES) }.declarations
end

# Aliases and interfaces as they are written, and each typed method by the constant that defines it.
def typed_signatures
  shared, members_by_constant = [], {}
  visit = lambda do |declarations|
    declarations.each do |declaration|
      name = declaration.name.to_s.delete_prefix("::")
      case declaration
      when RBS::AST::Declarations::TypeAlias
        shared << "#{comment(declaration)}type #{name} = #{declaration.type}\n"
      when RBS::AST::Declarations::Interface
        methods = declaration.members.map { "  def #{_1.name}: #{_1.overloads.map { |overload| overload.method_type.to_s }.join(" | ")}\n" }
        shared << "#{comment(declaration)}interface #{name}\n#{methods.join}end\n"
      else
        methods = declaration.members.grep(RBS::AST::Members::MethodDefinition)
        members_by_constant[name] = methods.to_h { ["#{(_1.kind == :singleton) ? "." : "#"}#{_1.name}", _1] }
        visit.call(declaration.members.grep(RBS::AST::Declarations::Base))
      end
    end
  end
  visit.call(type_declarations)
  [shared, members_by_constant]
end

def comment(declaration)
  declaration.comment&.string&.lines&.map { "# #{_1}".rstrip + "\n" }&.join
end

# The module whose method Ruby calls: Gamba::Layout::Builder for what a document and its containers share. Only
# Gamba's own API is typed.
def defining_constant(constant_name, name)
  return constant_name unless constant_name.start_with?("Gamba")

  constant = Object.const_get(constant_name)
  bare = name.delete_prefix("#").delete_prefix(".").to_sym
  owner = name.start_with?(".") ? constant.method(bare).owner : constant.instance_method(bare).owner
  owner.singleton_class? ? constant_name : owner.name
end

# Each constant as Ruby knows it: a class with its superclass, or a module, and its namespaces.
def declaration(constant_name)
  constant = Object.const_get(constant_name)
  return "module #{constant_name}" if constant.instance_of?(Module)

  superclass = constant.superclass
  (superclass && superclass != Object) ? "class #{constant_name} < ::#{superclass.name}" : "class #{constant_name}"
end

# The superclasses of Gamba's, Prawn's and PDF::Core's, which RBS needs declared too.
def superclass_names(constant_name)
  constant = Object.const_get(constant_name)
  return [] unless constant.is_a?(Class)

  names = []
  while (constant = constant.superclass) && constant.name&.match?(/\A(?:Gamba|Prawn|PDF)::/)
    names << constant.name
  end
  names
end

def signatures
  methods_by_constant = Hash.new { |hash, key| hash[key] = {} }
  CONTRACTS.each do |path|
    YAML.load_file(File.join(ROOT, path)).each do |constant_name, methods|
      methods.each do |name, details|
        entries = details.is_a?(Hash) ? details.fetch("parameters") : details
        methods_by_constant[constant_name][name] ||= entries
      end
    end
  end

  shared, members_by_constant = typed_signatures
  used = Hash.new { |hash, key| hash[key] = [] }
  lines_by_constant = methods_by_constant.to_h do |constant_name, methods|
    lines = methods.to_h do |name, entries|
      owner = defining_constant(constant_name, name)
      typed = members_by_constant.dig(owner, name)
      check_type("#{owner}#{name}", typed, entries) if typed
      used[owner] << name if typed
      [name, method_signature(name, entries, typed)]
    end
    [constant_name, lines]
  end
  # A module typed only to give its methods to the contract's classes is not declared; any other is, as it is.
  members_by_constant.each do |constant_name, members|
    next if methods_by_constant.key?(constant_name) || (members.empty? && members_by_constant.keys.any? { _1.start_with?("#{constant_name}::") })
    next if used.key?(constant_name) && (members.keys - used[constant_name]).empty?
    raise "#{TYPES}: #{constant_name} gives #{used[constant_name].join(", ")} to the contract's classes but not the rest of its methods" if used.key?(constant_name)

    lines_by_constant[constant_name] = members.to_h { |name, member| [name, method_signature(name, nil, member)] }
  end
  # A Data class answers its members, which no contract lists, and its new takes what its initialize does: RBS's
  # Data.new takes nothing.
  lines_by_constant.each do |constant_name, lines|
    constant = Object.const_get(constant_name)
    next unless constant.is_a?(Class) && constant < Data

    constant.members.each { |member| lines["##{member}"] ||= "def #{member}: () -> untyped" }
    lines[".new"] ||= lines["#initialize"].sub("def initialize:", "def self.new:").sub(/-> void\z/, "-> instance") if lines["#initialize"]
  end
  members_by_constant.each do |constant_name, members|
    unused = members.keys - used[constant_name]
    raise "#{TYPES}: #{constant_name} types #{unused.join(", ")}, which no contract lists" if methods_by_constant.key?(constant_name) && !unused.empty?
  end

  superclasses = lines_by_constant.keys.flat_map { superclass_names(_1) }
  namespaces = (lines_by_constant.keys + superclasses).flat_map { |name| name.split("::").each_index.map { name.split("::").first(_1 + 1).join("::") } }.uniq
  body = +"# Generated by script/signatures.rb from test/contract/*.yml and test/contract/gamba.rbs: do not edit.\n"
  shared.each { body << "\n#{_1}" }
  (namespaces - lines_by_constant.keys).sort.each { body << "\n#{declaration(_1)}\nend\n" }
  lines_by_constant.sort.each do |constant_name, lines|
    body << "\n#{declaration(constant_name)}\n"
    lines.sort.each { |_, line| body << "  #{line}\n" }
    body << "end\n"
  end
  body
end

written = signatures
if ARGV.include?("--check")
  abort "sig/gamba.rbs is out of date: run bundle exec ruby script/signatures.rb" unless File.exist?(OUTPUT) && File.read(OUTPUT) == written
else
  Dir.mkdir(File.dirname(OUTPUT)) unless Dir.exist?(File.dirname(OUTPUT))
  File.write(OUTPUT, written)
end
