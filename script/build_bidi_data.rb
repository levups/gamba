# frozen_string_literal: true

# Writes data/unicode/bidi.txt, the bidirectional classes, paired brackets and mirrored glyphs Gamba::Bidi reads,
# from the Unicode Character Database files `rake corpus:fetch` puts in corpus/cache/unicode:
#
#   ruby script/build_bidi_data.rb [corpus/cache/unicode] > data/unicode/bidi.txt

directory = ARGV.fetch(0, File.expand_path("../corpus/cache/unicode", __dir__))
read = ->(name) { File.read(File.join(directory, name), encoding: "UTF-8") }
version = read.call("DerivedBidiClass.txt")[/\A# DerivedBidiClass-(\d+\.\d+\.\d+)\.txt/, 1] or abort "#{directory} holds no DerivedBidiClass.txt"

# The long names the @missing lines give the default classes in.
CLASS_BY_LONG_NAME = {"Left_To_Right" => "L", "Right_To_Left" => "R", "Arabic_Letter" => "AL", "European_Terminator" => "ET"}.freeze
RANGE = /\A(\h+)(?:\.\.(\h+))?\z/

class_by_code_point = {}
assign = lambda do |range, bidi_class|
  first, last = range.match(RANGE).captures
  (first.hex..(last || first).hex).each { |code_point| class_by_code_point[code_point] = bidi_class }
end
read.call("DerivedBidiClass.txt").each_line do |line|
  if (missing = line.match(/\A# @missing: (\S+); (\w+)/))
    assign.call(missing[1], CLASS_BY_LONG_NAME.fetch(missing[2])) unless missing[2] == "Left_To_Right"
  elsif !line.start_with?("#") && !line.strip.empty?
    range, bidi_class = line.split("#").first.split(";").map(&:strip)
    assign.call(range, bidi_class)
  end
end

puts "# Unicode #{version}: bidirectional classes (DerivedBidiClass.txt, L where none is listed), paired brackets"
puts "# (BidiBrackets.txt) and mirrored glyphs (BidiMirroring.txt). Written by script/build_bidi_data.rb: do not edit."
puts "classes"
ranges = []
class_by_code_point.keys.sort.each do |code_point|
  bidi_class = class_by_code_point[code_point]
  last = ranges.last
  if last && last[1] == code_point - 1 && last[2] == bidi_class
    last[1] = code_point
  else
    ranges << [code_point, code_point, bidi_class]
  end
end
ranges.each { |first, last, bidi_class| puts format("%04X %04X %s", first, last, bidi_class) unless bidi_class == "L" }

puts "brackets"
read.call("BidiBrackets.txt").each_line do |line|
  next if line.start_with?("#") || line.strip.empty?

  code_point, pair, type = line.split("#").first.split(";").map(&:strip)
  puts "#{code_point} #{pair} #{type}"
end

puts "mirroring"
read.call("BidiMirroring.txt").each_line do |line|
  next if line.start_with?("#") || line.strip.empty?

  puts line.split("#").first.split(";").map(&:strip).join(" ")
end
