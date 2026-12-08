# frozen_string_literal: true

# Merges LABELS one-page shipping labels with Gamba.combine, as a carrier's batch: each label embeds a subset of the
# same TrueType font, the same PNG logo and its own Code 128 barcode. Prints, without JIT then with YJIT, the median
# over PROCESSES fresh processes of the median of ITERATIONS merges, the objects one merge allocates, the merged
# file's weight, and two peak memories: the process that merges, and the same process reading the labels without
# merging them, so that the difference is what merging costs.
#
#   bundle exec rake bench:combine      # LABELS=500 BENCH_ITERATIONS=10 BENCH_PROCESSES=5 by default

require "json"
require "open3"
require "rbconfig"
require "tmpdir"

LABELS = Integer(ENV.fetch("LABELS", "500"))
ITERATIONS = Integer(ENV.fetch("BENCH_ITERATIONS", "10"))
PROCESSES = Integer(ENV.fetch("BENCH_PROCESSES", "5"))
DATA_DIRECTORY = File.expand_path("../corpus/cache/prawn/data", __dir__)
LIB_DIRECTORY = File.expand_path("../lib", __dir__)
TIME_COMMAND = RUBY_PLATFORM.include?("darwin") ? ["/usr/bin/time", "-l"] : ["/usr/bin/time", "-v"]
# Without /usr/bin/time, Linux gives the peak in /proc, which the measured process reads as it ends.
PROC_STATUS = "/proc/self/status"
TIMED = File.executable?(TIME_COMMAND.first)
abort "Peak memory needs /usr/bin/time or #{PROC_STATUS}" unless TIMED || File.exist?(PROC_STATUS)

def peak_memory_megabytes(time_report)
  if !TIMED
    (Integer(File.read(PROC_STATUS)[/^VmHWM:\s+(\d+) kB/, 1]) / 1024.0).round(1)
  elsif RUBY_PLATFORM.include?("darwin")
    (Integer(time_report[/(\d+)\s+maximum resident set size/, 1]) / 1_048_576.0).round(1)
  else
    (Integer(time_report[/Maximum resident set size \(kbytes\): (\d+)/, 1]) / 1024.0).round(1)
  end
end

# Run in a process of its own: reads the labels, merges them unless only reading, and prints one JSON line.
def measure(directory, merge)
  require "gamba"
  labels = Dir[File.join(directory, "*.pdf")].sort.map { File.binread(_1) }
  return puts(JSON.generate(labels: labels.size, **own_peak_memory)) unless merge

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
  puts JSON.generate(median_milliseconds: (durations.sort[durations.size / 2] * 1000).round(1), allocations:, bytes: pdf.bytesize, **own_peak_memory)
end

def own_peak_memory
  TIMED ? {} : {peak_memory_megabytes: peak_memory_megabytes(nil)}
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

def run(directory, jit, merge)
  command = [*(TIME_COMMAND if TIMED), RbConfig.ruby, *jit, "-I", LIB_DIRECTORY, __FILE__, merge ? "--merge" : "--read", directory, *jit]
  output, report, status = Open3.capture3(*command)
  abort "#{command.join(" ")} failed (#{status}):\n#{report.scrub}" unless status.success?

  measures = JSON.parse(output.lines.last, symbolize_names: true)
  TIMED ? measures.merge(peak_memory_megabytes: peak_memory_megabytes(report)) : measures
end

def median(values)
  sorted = values.sort
  sorted[sorted.size / 2]
end

if (mode = ARGV.first&.delete_prefix("--")) && %w[merge read].include?(mode)
  # A Ruby built without YJIT only warns on --yjit and runs the interpreter: its numbers would pass for YJIT's.
  if ARGV[2] == "--yjit" && !(defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?)
    abort "#{RUBY_DESCRIPTION} was built without YJIT: build Ruby with YJIT to measure it"
  end
  measure(ARGV.fetch(1), mode == "merge")
  exit
end

abort "Prawn's data is missing: bundle exec rake corpus:fetch" unless File.directory?(DATA_DIRECTORY)
Dir.mktmpdir("gamba-combine-bench") do |directory|
  write_labels(directory)
  label_bytes = Dir[File.join(directory, "*.pdf")].sum { File.size(_1) }
  puts "#{LABELS} labels, #{label_bytes} bytes, #{RUBY_DESCRIPTION}"
  {"no JIT" => [], "YJIT" => ["--yjit"]}.each do |name, jit|
    merges = []
    reads = []
    # Merging and reading take turns, so that a slower moment of the machine falls on both.
    PROCESSES.times do
      merges << run(directory, jit, true)
      reads << run(directory, jit, false)
    end
    measures = merges.first.keys.to_h { |key| [key, median(merges.map { _1[key] })] }
    read_megabytes = median(reads.map { _1[:peak_memory_megabytes] })
    puts format("%-7s %s, peak memory reading only %s MB", name, measures.map { |key, value| "#{key} #{value}" }.join(", "), read_megabytes)
  end
end
