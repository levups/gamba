# frozen_string_literal: true

# Writes data/unicode/joining.txt, the joining types Gamba::ArabicShaping reads, from the Unicode Character
# Database file `rake corpus:fetch` puts in corpus/cache/unicode:
#
#   ruby script/build_joining_data.rb [corpus/cache/unicode] > data/unicode/joining.txt

directory = ARGV.fetch(0, File.expand_path("../corpus/cache/unicode", __dir__))
source = File.read(File.join(directory, "DerivedJoiningType.txt"), encoding: "UTF-8")
version = source[/\A# DerivedJoiningType-(\d+\.\d+\.\d+)\.txt/, 1] or abort "#{directory} holds no DerivedJoiningType.txt"

type_by_code_point = {}
source.each_line do |line|
  next if line.start_with?("#") || line.strip.empty?

  range, joining_type = line.split("#").first.split(";").map(&:strip)
  first, last = range.split("..").map(&:hex)
  (first..(last || first)).each { |code_point| type_by_code_point[code_point] = joining_type }
end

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

puts "# Unicode #{version}: joining types (DerivedJoiningType.txt, which adds the transparent marks to"
puts "# ArabicShaping.txt), U where none is listed. Written by script/build_joining_data.rb: do not edit."
ranges.each { |first, last, joining_type| puts format("%04X %04X %s", first, last, joining_type) }
