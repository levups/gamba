# frozen_string_literal: true

# Merges LABELS one-page shipping labels with Gamba.combine, as a carrier's batch: each label embeds a subset of the
# same TrueType font, the same PNG logo and its own Code 128 barcode. Peak memory comes from a process that merges
# once, next to one that only reads the labels, so that the difference is what one merge costs.
#
#   bundle exec rake bench:combine      # LABELS=500 BENCH_ITERATIONS=10 BENCH_PROCESSES=5 by default

require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "measurement"
require_relative "native_bench"

LABELS = Integer(ENV.fetch("LABELS", "500"))
ITERATIONS = Integer(ENV.fetch("BENCH_ITERATIONS", "10"))
PROCESSES = Integer(ENV.fetch("BENCH_PROCESSES", "5"))
DATA_DIRECTORY = NativeBench::DATA_DIRECTORY
LIB_DIRECTORY = File.expand_path("../lib", __dir__)
MODES = %w[--time --merge --read].freeze

def measure(directory, mode)
  require "gamba"
  labels = Dir[File.join(directory, "*.pdf")].sort.map { File.binread(_1) }
  jit = %w[YJIT ZJIT].find { |name| RubyVM.const_defined?(name) && RubyVM.const_get(name).enabled? }
  # Loads the merging code and its encodings in every mode, so that reading only does not weigh 1.5 MB less for it.
  Gamba.combine(labels.first(1))
  measures =
    case mode
    when "--read" then {labels: labels.size}
    when "--merge" then {bytes: Gamba.combine(labels).bytesize}
    else time(labels)
    end
  puts JSON.generate(jit:, **measures)
end

def time(labels)
  Gamba.combine(labels)
  GC.start
  allocations_before = GC.stat(:total_allocated_objects)
  Gamba.combine(labels)
  allocations = GC.stat(:total_allocated_objects) - allocations_before
  durations = Array.new(ITERATIONS) do
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Gamba.combine(labels)
    Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
  end
  {median_milliseconds: Measurement.median(durations.map { _1 * 1000 }).round(1), allocations:}
end

def write_labels(directory)
  require "gamba/prawn"
  LABELS.times do |index|
    pdf = Prawn::Document.new(page_size: [288, 432], margin: 18) do |label|
      label.font_families.update("DejaVuSans" => {normal: "#{DATA_DIRECTORY}/fonts/DejaVuSans.ttf", bold: "#{DATA_DIRECTORY}/fonts/DejaVuSans-Bold.ttf"})
      label.font "DejaVuSans", size: 10
      label.image "#{DATA_DIRECTORY}/images/prawn.png", width: 60
      label.move_down 12
      label.text "Alice Example", style: :bold, size: 14
      label.text "#{index + 1} Example Street\n75001 Paris\nFrance"
      label.move_down 12
      label.text "Parcel #{index + 1} of #{LABELS}, #{(index % 7) + 1}.#{index % 10} kg"
      label.move_down 12
      label.barcode format("EX%09dFR", index), type: :code128, width: 252, height: 80, text: true
    end
    File.binwrite(File.join(directory, format("%04d.pdf", index)), pdf.render)
  end
end

def run(directory, jit, flag, mode)
  command = [*Measurement::TIME_COMMAND, RbConfig.ruby, flag, "-I", LIB_DIRECTORY, __FILE__, mode, directory]
  output, report, status = Open3.capture3(*command)
  abort "#{command.join(" ")} failed (#{status}):\n#{report.scrub}" unless status.success?

  measures = JSON.parse(output.lines.last, symbolize_names: true)
  # A Ruby built without YJIT only warns on --yjit and runs the interpreter, and RUBY_ZJIT_ENABLE or RUBYOPT can turn
  # ZJIT on: either way the numbers would pass for another row's.
  if (ran = measures.delete(:jit)) != jit
    abort "#{command.join(" ")} ran #{ran || "without JIT"}: build Ruby with YJIT, unset RUBY_ZJIT_ENABLE and RUBYOPT"
  end
  measures.merge(peak_memory_megabytes: Measurement.peak_memory_megabytes(report))
end

if MODES.include?(ARGV.first)
  measure(ARGV.fetch(1), ARGV.first)
  exit
end

abort "Peak memory needs #{Measurement::TIME_COMMAND.first}" unless File.executable?(Measurement::TIME_COMMAND.first)
abort "Prawn's data is missing: bundle exec rake corpus:fetch" unless File.directory?(DATA_DIRECTORY)

Dir.mktmpdir("gamba-combine-bench") do |directory|
  write_labels(directory)
  label_bytes = Dir[File.join(directory, "*.pdf")].sum { File.size(_1) }
  puts "#{LABELS} labels, #{label_bytes} bytes, #{RUBY_DESCRIPTION}"
  # --disable-yjit, as RUBY_YJIT_ENABLE or RUBYOPT would turn YJIT on in the row without JIT.
  {nil => "--disable-yjit", "YJIT" => "--yjit"}.each do |jit, flag|
    samples_by_mode = MODES.to_h { |mode| [mode, []] }
    # The modes take turns, so that a slower moment of the machine falls on each.
    PROCESSES.times { MODES.each { |mode| samples_by_mode[mode] << run(directory, jit, flag, mode) } }
    timing, merging, reading = samples_by_mode.values.map { |samples| Measurement.median_by_key(samples) }
    puts format(
      "%-7s median %s ms, %s allocations, merged file %s bytes, peak memory merging once %s MB, reading only %s MB",
      jit || "no JIT", timing[:median_milliseconds], timing[:allocations], merging[:bytes], merging[:peak_memory_megabytes], reading[:peak_memory_megabytes]
    )
  end
end
