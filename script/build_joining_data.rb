# frozen_string_literal: true

# Writes data/unicode/joining.txt, the joining types and the Arabic marks' combining classes Gamba::ArabicShaping
# reads, from the Unicode Character Database files `rake corpus:fetch` puts in corpus/cache/unicode:
#
#   ruby script/build_joining_data.rb [corpus/cache/unicode] > data/unicode/joining.txt

directory = ARGV.fetch(0, File.expand_path("../corpus/cache/unicode", __dir__))
read = ->(name) { File.read(File.join(directory, name), encoding: "UTF-8") }
source = read.call("DerivedJoiningType.txt")
version = source[/\A# DerivedJoiningType-(\d+\.\d+\.\d+)\.txt/, 1] or abort "#{directory} holds no DerivedJoiningType.txt"
# The Arabic blocks: Arabic, Arabic Supplement, Arabic Extended-B and Extended-A.
ARABIC_BLOCKS = [0x0600..0x06FF, 0x0750..0x077F, 0x0870..0x08FF].freeze

each_entry = lambda do |text, &block|
  text.each_line do |line|
    next if line.start_with?("#") || line.strip.empty?

    range, value = line.split("#").first.split(";").map(&:strip)
    first, last = range.split("..").map(&:hex)
    (first..(last || first)).each { |code_point| block.call(code_point, value) }
  end
end

type_by_code_point = {}
each_entry.call(source) { |code_point, joining_type| type_by_code_point[code_point] = joining_type }

ranges = []
type_by_code_point.keys.sort.each do |code_point|
  joining_type = type_by_code_point[code_point]
  last = ranges.last
  if last && last[1] == code_point - 1 && last[2] == joining_type
    last[1] = code_point
  else
    ranges << [code_point, code_point, joining_type]
  end
end

combining_class_by_code_point = {}
each_entry.call(read.call("DerivedCombiningClass.txt")) do |code_point, combining_class|
  next if combining_class == "0" || ARABIC_BLOCKS.none? { _1.cover?(code_point) }

  combining_class_by_code_point[code_point] = combining_class
end

puts "# Unicode #{version}: joining types (DerivedJoiningType.txt, which adds the transparent marks to"
puts "# ArabicShaping.txt), U where none is listed, then the canonical combining class of the Arabic blocks' marks"
puts "# (DerivedCombiningClass.txt). Written by script/build_joining_data.rb: do not edit."
puts "joining"
ranges.each { |first, last, joining_type| puts format("%04X %04X %s", first, last, joining_type) }
puts "combining"
combining_class_by_code_point.sort.each { |code_point, combining_class| puts format("%04X %s", code_point, combining_class) }
