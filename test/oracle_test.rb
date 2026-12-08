# frozen_string_literal: true

require_relative "test_helper"
require "yaml"

# Every example of Prawn's manual, rendered by Prawn and by ORACLE_CANDIDATE (Gamba by default). The examples in
# test/oracle_passing.txt must stay identical; any other one that becomes identical must be added there.
class OracleTest < Minitest::Test
  PASSING_LIST = File.join(__dir__, "oracle_passing.txt")
  DIVERGENCES = YAML.load_file(File.join(__dir__, "divergences.yml"))
  # An example can show several bugs.
  DIVERGENCES_BY_EXAMPLE = DIVERGENCES.flat_map { |divergence| divergence.fetch("examples").map { [_1, divergence] } }
    .group_by(&:first).transform_values { _1.map(&:last) }
  CANDIDATE = ENV.fetch("ORACLE_CANDIDATE", "gamba")
  OUTPUT_DIRECTORY = File.join(Oracle::ROOT, "tmp/oracle")

  if Oracle.manual_chapters.empty?
    define_method(:test_corpus) { skip CORPUS_MISSING_MESSAGE }
  else
    reference = Oracle.render("prawn", Oracle.example_files, File.join(OUTPUT_DIRECTORY, "reference"))
    raise "Prawn cannot render the manual: #{reference.failure}" if reference.failure

    candidate = Oracle.render(CANDIDATE, Oracle.example_files, File.join(OUTPUT_DIRECTORY, CANDIDATE))
    # Prawn fixing the bugs as Gamba does, through the switches of test/support/oracle_render.rb (prawn_switch), for
    # the examples of those bugs only: all of them at once to compare with Gamba, as an example can show two, and each
    # alone on its own examples, to prove it still fixes them.
    names_by_switch = DIVERGENCES.select { _1.key?("prawn_switch") }.group_by { _1["prawn_switch"] }
      .transform_values { |divergences| divergences.flat_map { _1["examples"] }.uniq }
    switched_names = names_by_switch.values.flatten.uniq
    render_switched = lambda do |names, directory, switches|
      paths = names.map { Oracle.example_file(_1) || raise("test/divergences.yml names an unknown example: #{_1}") }.uniq
      Oracle.render("prawn", paths, File.join(OUTPUT_DIRECTORY, directory), switches).tap do |rendering|
        raise "Prawn cannot render with #{switches.keys.join(", ")}: #{rendering.failure}" if rendering.failure
      end
    end
    switched_by_example = if switched_names.empty?
      {}
    else
      switched = render_switched.call(switched_names, "switched", names_by_switch.keys.to_h { [_1, "1"] })
      switched_names.to_h { [_1, switched] }
    end
    alone_by_switch = names_by_switch.to_h { |switch, names| [switch, render_switched.call(names, switch.downcase, switch => "1")] }
    passing_names = File.foreach(PASSING_LIST, chomp: true).reject { |line| line.empty? || line.start_with?("#") }
    passing_names = Oracle.example_names(reference) if CANDIDATE == "prawn"

    Oracle.example_names(reference).each do |name|
      define_method("test_#{name}") do
        divergences = DIVERGENCES_BY_EXAMPLE.fetch(name, [])
        skip "Prawn bug, see test/divergences.yml: #{divergences.first["bug"]}" if CANDIDATE == "prawn" && divergences.any?

        crash = divergences.find { _1.key?("prawn_raises") }
        differences = if crash
          Oracle.fixed_crash_differences(reference, candidate, name, crash["prawn_raises"])
        elsif (switched = switched_by_example[name])
          assert Oracle.switched?(switched, name), "the switches of test/divergences.yml no longer change how Prawn draws #{name}"
          Oracle.differences(switched, candidate, name)
        else
          Oracle.differences(reference, candidate, name)
        end
        expected_differences = divergences.flat_map { _1.fetch("differences", nil) || [] }
        if passing_names.include?(name)
          assert expected?(differences, expected_differences),
            "#{name} no longer matches Prawn, but for test/divergences.yml: #{differences.inspect}"
        elsif expected?(differences, expected_differences)
          flunk "#{name} now renders as expected: add it to test/oracle_passing.txt"
        else
          skip differences.first
        end
      end
    end

    define_method(:test_every_divergence_still_shows_in_prawn) do
      DIVERGENCES_BY_EXAMPLE.each do |name, divergences|
        assert_includes Oracle.example_names(reference), name, "test/divergences.yml names an unknown example"
        next unless divergences.any? { _1["prawn_writes_invalid_pdf"] }

        refute_nil Oracle.invalidity(File.join(reference.directory, "#{name}.pdf")), "Prawn no longer shows the bug in #{name}"
      end
      alone_by_switch.each do |switch, alone|
        assert_empty switch_failures(alone, reference, switch, names_by_switch[switch]).values
      end
    end

    # Prawn rendered without any switch, as with one that does nothing: each switch's check must fail on each example.
    define_method(:test_a_switch_that_does_nothing_fails_its_check) do
      skip "no prawn_switch in test/divergences.yml" if switched_names.empty?

      unswitched = render_switched.call(switched_names, "unswitched", {})
      names_by_switch.each do |switch, names|
        assert_equal names.sort, switch_failures(unswitched, reference, switch, names).keys.sort, switch
      end
    end

    define_method(:test_passing_list_names_existing_examples) do
      assert_empty passing_names - Oracle.example_names(reference), "unknown examples in test/oracle_passing.txt"
    end
  end

  # The examples where Prawn, rendered with the switch alone, does not take it or draws as without it, each with why.
  def switch_failures(rendering, reference, switch, names)
    names.to_h do |name|
      [name, [("#{switch} no longer changes how Prawn draws #{name}" unless Oracle.switched?(rendering, name, switch)),
        ("Prawn no longer shows the bug in #{name} with #{switch} alone" if Oracle.differences(rendering, reference, name).empty?)].compact]
    end.reject { _2.empty? }
  end

  # A difference declared between slashes is a pattern: pixel counts vary with the mutool version.
  def expected?(differences, expected_differences)
    differences.size == expected_differences.size &&
      differences.zip(expected_differences).all? do |difference, expected|
        (expected.start_with?("/") && expected.end_with?("/")) ? difference.match?(Regexp.new(expected[1..-2])) : difference == expected
      end
  end
end
