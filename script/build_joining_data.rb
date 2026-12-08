# frozen_string_literal: true

# Writes data/unicode/joining.txt, the joining types and the marks' combining classes Gamba::ArabicShaping reads, from the Unicode Character Database files `rake corpus:fetch` puts in corpus/cache/unicode:
#
#   ruby script/build_joining_data.rb [corpus/cache/unicode] > data/unicode/joining.txt

directory = ARGV.fetch(0, File.expand_path("../corpus/cache/unicode", __dir__))
read = ->(name) { File.read(File.join(directory, name), encoding: "UTF-8") }
source = read.call("DerivedJoiningType.txt")
version = source[/\A# DerivedJoiningType-(\d+\.\d+\.\d+)\.txt/, 1] or abort "#{directory} holds no DerivedJoiningType.txt"
each_entry = lambda do |text, &block|
  text.each_line do |line|
    next if line.start_with?("#") || line.strip.empty?

    range, value = line.split("#").first.split(";").map(&:strip)
    first, last = range.split("..").map(&:hex)
    (first..(last || first)).each { |code_point| block.call(code_point, value) }
  end
end

# [first, last, value] for each run of consecutive code points with the same value.
ranges = lambda do |value_by_code_point|
  value_by_code_point.sort.each_with_object([]) do |(code_point, value), runs|
    last = runs.last
    if last && last[1] == code_point - 1 && last[2] == value
      last[1] = code_point
    else
      runs << [code_point, code_point, value]
    end
  end
end

type_by_code_point = {}
each_entry.call(source) { |code_point, joining_type| type_by_code_point[code_point] = joining_type }

combining_class_by_code_point = {}
each_entry.call(read.call("DerivedCombiningClass.txt")) do |code_point, combining_class|
  combining_class_by_code_point[code_point] = combining_class unless combining_class == "0"
end

puts "# Unicode #{version}: joining types (DerivedJoiningType.txt, which adds the transparent marks to"
puts "# ArabicShaping.txt), U where none is listed, then the canonical combining class of every mark that has one"
puts "# (DerivedCombiningClass.txt). Written by script/build_joining_data.rb: do not edit."
{"joining" => type_by_code_point, "combining" => combining_class_by_code_point}.each do |section, value_by_code_point|
  puts section
  ranges.call(value_by_code_point).each { |first, last, value| puts format("%04X %04X %s", first, last, value) }
end
