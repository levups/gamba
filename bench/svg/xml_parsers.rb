# frozen_string_literal: true

# Measures the XML parsers SVG support could use, on prawn-svg's sample SVGs and the drawing of bench/svg/drawing.rb:
# parse time and allocations, the share of rendering that parsing takes, and how each parser meets hostile input.
# Run it without JIT and with YJIT:
#
#   bundle exec ruby [--yjit] -Ilib bench/svg/xml_parsers.rb
#
# The SVG code walks REXML elements and queries them with REXML's XPath, so any parser has to hand it a REXML tree:
# REXML::Document.new, or Prawn::SVG::XMLParser, which builds the same tree. Nokogiri is measured alone and building
# that tree through SAX, and Ox (`gem install ox`, then run without Bundler) alone: both are C extensions, which the
# gem does not take.

require "gamba/prawn"
require "gamba/svg"
require "rexml/document"
require "timeout"
begin
  require "nokogiri"
rescue LoadError
  # Measured only when the bundle has it.
end
begin
  require "ox"
rescue LoadError
  # Measured only when installed.
end

ROUNDS = Integer(ENV.fetch("ROUNDS", "9"))
SAMPLE_DIRECTORY = File.expand_path("../../corpus/cache/prawn-svg/spec", __dir__)
abort "Run `bundle exec rake corpus:fetch` first: #{SAMPLE_DIRECTORY} is missing" unless File.directory?(SAMPLE_DIRECTORY)

# The drawing bench/svg/drawing.rb renders, read by running it against a recorder.
drawings = []
recorder = Object.new
recorder.define_singleton_method(:svg) { |data, **| drawings << data }
recorder.define_singleton_method(:start_new_page) {}
recorder.define_singleton_method(:bounds) { Struct.new(:width).new(500) }
recorder.instance_eval(File.read(File.join(__dir__, "drawing.rb")), File.join(__dir__, "drawing.rb"))
SAMPLES = Dir["#{SAMPLE_DIRECTORY}/sample_svg/*.svg"].sort.map { File.binread(_1) }
DRAWING = drawings.first

# The REXML tree a Nokogiri SAX parse builds: what an adapter would hand the SVG code.
if defined?(Nokogiri)
  class NokogiriToREXML < Nokogiri::XML::SAX::Document
    attr_reader :document

    def initialize
      super
      @document = REXML::Document.new
      @context = @document
    end

    def start_element(name, attributes = [])
      element = @context.add_element(name)
      attributes.each { |key, value| element.attributes[key] = REXML::Attribute.new(key, value) }
      @context = element
    end

    def end_element(_name)
      @context = @context.parent
    end

    def characters(text)
      @context.add_text(text)
    end

    def cdata_block(text)
      @context.add(REXML::CData.new(text))
    end

    def error(message)
      raise REXML::ParseException, message
    end
  end
end

PARSERS = {
  "REXML" => ->(data) { REXML::Document.new(data) },
  "Prawn::SVG::XMLParser" => ->(data) { Gamba::Prawn::SVG::XMLParser.parse(data) }
}
if defined?(Nokogiri)
  PARSERS["Nokogiri (C)"] = ->(data) { Nokogiri::XML(data) }
  PARSERS["Nokogiri SAX to REXML (C)"] = ->(data) { NokogiriToREXML.new.tap { Nokogiri::XML::SAX::Parser.new(_1).parse(data) }.document }
end
PARSERS["Ox (C)"] = ->(data) { Ox.load(data, mode: :generic, effort: :strict) } if defined?(Ox)

def cpu_time
  Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
end

# Median CPU time of ROUNDS runs, and the objects one run allocates.
def measure(inputs, &block)
  run = -> { inputs.each(&block) }
  run.call
  durations = Array.new(ROUNDS) do
    started_at = cpu_time
    run.call
    cpu_time - started_at
  end
  GC.start
  allocations_before = GC.stat(:total_allocated_objects)
  run.call
  [durations.sort[ROUNDS / 2], GC.stat(:total_allocated_objects) - allocations_before]
end

def render(data)
  Prawn::Document.new { svg data, enable_file_requests_with_root: SAMPLE_DIRECTORY }.render
rescue
  # prawn-svg's samples include broken documents on purpose, and texts PDF's built-in fonts cannot encode.
end

$stderr.reopen(File::NULL) # Warnings about what the samples draw.
puts "Ruby #{RUBY_VERSION}, #{(defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?) ? "YJIT" : "no JIT"}, median CPU time of #{ROUNDS} runs"

{"#{SAMPLES.size} prawn-svg samples" => SAMPLES, "bench/svg/drawing.rb" => [DRAWING]}.each do |label, inputs|
  rendering, = measure(inputs) { render(_1) }
  baseline = nil
  puts "", "#{label} (#{inputs.sum(&:bytesize)} bytes), rendered in #{(rendering * 1000).round(1)} ms"
  PARSERS.each do |name, parser|
    duration, allocations = measure(inputs) { parser.call(_1) }
    baseline ||= duration
    puts format("  %-26s %8.2f ms  %5.2fx REXML  %5.1f%% of rendering  %8d objects", name, duration * 1000, baseline / duration, 100 * duration / rendering, allocations)
  end
end

laughs = %(<!ENTITY a "aaaaaaaaaa">) + (1..9).map { |level| %(<!ENTITY #{("a".ord + level).chr} "#{"&#{("a".ord + level - 1).chr};" * 10}">) }.join
HOSTILE = {
  "Billion laughs" => %(<!DOCTYPE svg [#{laughs}]><svg xmlns="http://www.w3.org/2000/svg"><text>&j;</text></svg>),
  "External entity" => %(<!DOCTYPE svg [<!ENTITY x SYSTEM "file:///etc/passwd">]><svg xmlns="http://www.w3.org/2000/svg"><text>&x;</text></svg>),
  "100,000 levels deep" => %(<svg xmlns="http://www.w3.org/2000/svg">#{"<g>" * 100_000}#{"</g>" * 100_000}</svg>),
  "10 MB attribute" => %(<svg xmlns="http://www.w3.org/2000/svg"><path d="#{"M0 0 " * 2_000_000}"/></svg>),
  "100,000 attributes" => %(<svg xmlns="http://www.w3.org/2000/svg"><g #{Array.new(100_000) { "a#{_1}=\"1\"" }.join(" ")}/></svg>),
  "Unclosed tag" => %(<svg xmlns="http://www.w3.org/2000/svg"><g></svg>),
  "Undeclared prefix" => %(<svg xmlns="http://www.w3.org/2000/svg"><x:g/></svg>),
  "Duplicate attribute" => %(<svg xmlns="http://www.w3.org/2000/svg"><g a="1" a="2"/></svg>),
  "Truncated" => %(<svg xmlns="http://www.w3.org/2000/svg"><rect width="1)
}

# Parsing, then reading every text and attribute the way Prawn::SVG::Document.check_tree! does, where REXML expands
# entities.
def read_everything(tree)
  case tree
  when REXML::Document, REXML::Element
    tree.each_recursive do |element|
      element.texts.each(&:value)
      element.attributes.each_attribute(&:value)
    end
  when defined?(Nokogiri) && Nokogiri::XML::Document
    tree.root&.traverse { |node| node.text? ? node.content : node.attribute_nodes.each(&:value) }
  end
end

puts "", "Hostile input: what each parser does, and how long it takes"
HOSTILE.each do |label, data|
  outcomes = PARSERS.map do |name, parser|
    started_at = cpu_time
    outcome = begin
      Timeout.timeout(20) { read_everything(parser.call(data)) }
      "parsed"
    rescue Timeout::Error
      "over 20 s"
    rescue SystemStackError, StandardError => exception
      exception.class.name
    end
    "#{name}: #{outcome} (#{((cpu_time - started_at) * 1000).round} ms)"
  end
  puts "  #{label}: #{outcomes.join("; ")}"
end
