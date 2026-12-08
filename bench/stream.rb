# frozen_string_literal: true

# Peak memory of a long report, written whole (`to_s`, then the bytes to a file), in pieces once built (`write`), and
# page by page as it is built (`stream`, Gamba.document(to:)), each in a fresh process:
# `bundle exec ruby [--yjit] bench/stream.rb [PAGES...]`, 1,000, 5,000 and 10,000 pages unless told.
# Peak memory varies from one process to the next: run it twice before reading a gap of a few megabytes.

require "json"
require "open3"
require "rbconfig"
require "tmpdir"

PAGES = ARGV.empty? ? [1_000, 5_000, 10_000] : ARGV.map { Integer(_1) }
# Linux gives the peak in /proc, which the child reads; macOS through time -l.
TIME_COMMAND = File.exist?("/proc/self/status") ? [] : ["/usr/bin/time", "-l"]

# Runs in the child: an account statement of PAGES pages, 40 lines to a page, with a footer counting the pages.
CHILD = <<~RUBY
  require "gamba"
  require "json"
  mode, pages, path = ARGV
  data = File.expand_path("corpus/cache/prawn/data", Dir.pwd)
  started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  options = (mode == "stream") ? {to: path} : {}
  document = Gamba.document(**options) do |document|
    document.register_font "DejaVuSans", normal: "\#{data}/fonts/DejaVuSans.ttf", bold: "\#{data}/fonts/DejaVuSans-Bold.ttf"
    document.style :default, font: "DejaVuSans", size: 9
    document.footer { |footer, page| footer.text "Page \#{page.number} of \#{page.total}", align: :right, size: 8 }
    Integer(pages).times do |page|
      document.text "Statement for alice@example.com, page \#{page + 1}", weight: :bold, size: 12
      40.times { |line| document.text "2026-11-\#{(line % 28) + 1}  Order \#{(page * 40) + line} for Post \#{line}, example.com  $\#{(line * 37) % 1000}.\#{line % 100}" }
      document.page_break
    end
  end
  case mode
  when "write" then document.write(path)
  when "to_s" then File.binwrite(path, document.to_s)
  end
  seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
  peak = File.exist?("/proc/self/status") ? Integer(File.read("/proc/self/status")[/VmHWM:\\s+(\\d+) kB/, 1]) * 1024 : nil
  puts JSON.generate(seconds: seconds.round(2), bytes: File.size(path), peak:)
RUBY

def peak_megabytes(result, report)
  (Integer(result["peak"] || report[/(\d+)\s+maximum resident set size/, 1]) / 1_048_576.0).round(1)
end

yjit = (defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?) ? ["--yjit"] : []
Dir.mktmpdir do |directory|
  child = File.join(directory, "child.rb")
  File.write(child, CHILD)
  PAGES.each do |pages|
    %w[to_s write stream].each do |mode|
      path = File.join(directory, "#{mode}.pdf")
      command = [*TIME_COMMAND, RbConfig.ruby, *yjit, "-I", File.expand_path("../lib", __dir__), child, mode, pages.to_s, path]
      output, report, status = Open3.capture3(*command, chdir: File.expand_path("..", __dir__))
      abort report unless status.success?
      result = JSON.parse(output.lines.last)
      puts format("%6d pages  %-6s  %7.1f MB peak  %6.1f s  %6.1f MB file", pages, mode, peak_megabytes(result, report), result["seconds"], result["bytes"] / 1_048_576.0)
    end
  end
end
