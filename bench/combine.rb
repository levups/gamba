# frozen_string_literal: true

# Merges LABELS one-page shipping labels with Gamba.combine, as a carrier's batch: each label embeds a subset of the
# same TrueType font, the same PNG logo and its own Code 128 barcode. The peak memory of a process that only reads the
# labels sits next to the merging one's, so that the difference is what merging costs.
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

def measure(directory, merge)
  require "gamba"
  labels = Dir[File.join(directory, "*.pdf")].sort.map { File.binread(_1) }
  yjit = defined?(RubyVM::YJIT) ? RubyVM::YJIT.enabled? : false
  return puts(JSON.generate(yjit:, labels: labels.size)) unless merge

  pdf = Gamba.combine(labels)
  GC.start
  allocations_before = GC.stat(:total_allocated_objects)
  Gamba.combine(labels)
  allocations = GC.stat(:total_allocated_objects) - allocations_before
  durations = Array.new(ITERATIONS) do
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Gamba.combine(labels)
    Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
  end
  puts JSON.generate(yjit:, median_milliseconds: Measurement.median(durations.map { _1 * 1000 }).round(1), allocations:, bytes: pdf.bytesize)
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

def run(directory, jit, mode)
  command = [*Measurement::TIME_COMMAND, RbConfig.ruby, jit, "-I", LIB_DIRECTORY, __FILE__, mode, directory]
  output, report, status = Open3.capture3(*command)
  abort "#{command.join(" ")} failed (#{status}):\n#{report.scrub}" unless status.success?

  measures = JSON.parse(output.lines.last, symbolize_names: true)
  # A Ruby built without YJIT only warns on --yjit and runs the interpreter: its numbers would pass for YJIT's.
  if measures.delete(:yjit) != (jit == "--yjit")
    abort "#{command.join(" ")} did not run #{jit}: build Ruby with YJIT to measure it"
  end
  measures.merge(peak_memory_megabytes: Measurement.peak_memory_megabytes(report))
end

if %w[--merge --read].include?(ARGV.first)
  measure(ARGV.fetch(1), ARGV.first == "--merge")
  exit
end

abort "Peak memory needs #{Measurement::TIME_COMMAND.first}" unless File.executable?(Measurement::TIME_COMMAND.first)
abort "Prawn's data is missing: bundle exec rake corpus:fetch" unless File.directory?(DATA_DIRECTORY)

Dir.mktmpdir("gamba-combine-bench") do |directory|
  write_labels(directory)
  label_bytes = Dir[File.join(directory, "*.pdf")].sum { File.size(_1) }
  puts "#{LABELS} labels, #{label_bytes} bytes, #{RUBY_DESCRIPTION}"
  # --disable-yjit, as RUBY_YJIT_ENABLE or RUBYOPT would turn YJIT on in the row without JIT.
  {"no JIT" => "--disable-yjit", "YJIT" => "--yjit"}.each do |name, jit|
    merges = []
    reads = []
    # Merging and reading take turns, so that a slower moment of the machine falls on both.
    PROCESSES.times do
      merges << run(directory, jit, "--merge")
      reads << run(directory, jit, "--read")
    end
    measures = Measurement.median_by_key(merges)
    read_megabytes = Measurement.median(reads.map { _1[:peak_memory_megabytes] })
    puts format("%-7s %s, peak memory reading only %s MB", name, measures.map { |key, value| "#{key} #{value}" }.join(", "), read_megabytes)
  end
end
