# frozen_string_literal: true

# How bench/compare.rb and bench/combine.rb read a child process's peak memory and the median of their samples.
module Measurement
  TIME_COMMAND = RUBY_PLATFORM.include?("darwin") ? ["/usr/bin/time", "-l"] : ["/usr/bin/time", "-v"]

  def self.peak_memory_megabytes(time_report)
    if RUBY_PLATFORM.include?("darwin")
      (Integer(time_report[/(\d+)\s+maximum resident set size/, 1]) / 1_048_576.0).round(1)
    else
      (Integer(time_report[/Maximum resident set size \(kbytes\): (\d+)/, 1]) / 1024.0).round(1)
    end
  end

  # Of an even count, the mean of the two middle values, so that no column leans to its slower half, rounded half to
  # even so that ties do not all lean up.
  def self.median(values)
    sorted = values.sort
    middle = sorted.size / 2
    return sorted[middle] if sorted.size.odd?

    mean = (sorted[middle - 1] + sorted[middle]) / 2.0
    sorted.all?(Integer) ? mean.round(half: :even) : mean.round(1, half: :even)
  end

  # The median of each measure across samples that share their keys.
  def self.median_by_key(samples)
    samples.first.keys.to_h { |key| [key, median(samples.map { |sample| sample[key] })] }
  end
end
