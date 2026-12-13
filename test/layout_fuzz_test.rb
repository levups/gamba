# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/layout_trees"
require_relative "support/pdf_objects"
require "open3"
require "stringio"
require "gamba/prawn"

# Random trees of native boxes from a seed, placed across pages: nothing drawn leaves the margins, no two lines
# overlap, a stack kept together stays on one page whenever it fits on an empty one, rendering twice gives the same
# bytes, and writing them as they are built the same pages. LAYOUT_FUZZ_SEED and LAYOUT_FUZZ_CASES choose them; a
# failure names the file holding the document, kept in tmp/layout_fuzz to reproduce it.
class LayoutFuzzTest < Minitest::Test
  SEED = Integer(ENV.fetch("LAYOUT_FUZZ_SEED", "20261113"))
  CASES = Integer(ENV.fetch("LAYOUT_FUZZ_CASES", "60"))
  DIRECTORY = File.join(Oracle::ROOT, "tmp/layout_fuzz")
  TOLERANCE = 0.01
  # Helvetica's ascender and descender, in ems: where a glyph's ink may reach above and below its baseline.
  ASCENDER = 0.718
  DESCENDER = 0.207
  # A tree whose boxes cannot fit their page or their width is refused; most must be placed.
  MINIMUM_PLACED_SHARE = 0.6
  TAGGED_SHARE = 4
  STREAMED_SHARE = 4
  TAGGED_FONT_DIRECTORY = File.join(Oracle::ROOT, "corpus/cache/prawn/data/fonts")

  # Each stack kept together as it is flowed: whether it fits on an empty page, and the ids of what it holds.
  module KeptStacks
    class << self
      attr_accessor :recorded, :repeated
    end

    def flow(prawn, cursor, left, width)
      if instance_variable_get(:@keep_together) && KeptStacks.recorded
        fits = height(prawn, width) <= cursor.page_height + Gamba::Layout::FIT_TOLERANCE_POINTS
        KeptStacks.recorded << [fits, KeptStacks.ids(self)]
      end
      super
    end

    def self.ids(node)
      case node
      when Gamba::Layout::Text then node.instance_variable_get(:@fragments).flat_map { _1[:text].scan(/\b[tc]\d{4}\b/) }.uniq
      when Gamba::Layout::Table then node.instance_variable_get(:@rows).flat_map { _1.values.flat_map { |value| value.scan(/\b[tc]\d{4}\b/) } }.uniq
      when Gamba::Layout::Svg then node.instance_variable_get(:@source).scan(/s\d{4}/)
      when Gamba::Layout::Container then node.instance_variable_get(:@children).flat_map { ids(_1) }.uniq
      else []
      end
    end
  end
  Gamba::Layout::Stack.prepend(KeptStacks)

  # The ids of each stack's header drawn again on the pages the stack goes on to: there by design, not split.
  module RepeatedHeaders
    def initialize(prawn, header, *)
      KeptStacks.repeated&.concat(KeptStacks.ids(header))
      super
    end
  end
  Gamba::Layout::HeaderBounds.prepend(RepeatedHeaders)

  def test_random_box_trees_are_placed_within_the_margins_without_overlaps
    FileUtils.rm_rf(DIRECTORY)
    FileUtils.mkdir_p(DIRECTORY)
    generator = LayoutTrees.new(SEED)
    placed = 0
    failures = CASES.times.filter_map do |index|
      source = generator.document
      path = File.join(DIRECTORY, format("tree_%04d.rb", index))
      File.write(path, source)
      problem = problem(source)
      next if problem == :refused

      placed += 1
      next File.delete(path) && nil unless problem

      "#{path}: #{problem}"
    end

    assert_empty failures, "seed #{SEED}"
    assert_operator placed, :>=, CASES * MINIMUM_PLACED_SHARE, "seed #{SEED}: too few trees fit their pages to test anything"
  end

  # Trees seeds once failed on, kept as generated: test/fixtures/layout_trees/seed_<seed>_tree_<index>.rb.
  def test_trees_of_past_failing_seeds_are_placed_without_problems
    Dir[File.join(__dir__, "fixtures/layout_trees/*.rb")].each do |path|
      assert_nil problem(File.read(path)), File.basename(path)
    end
  end

  # The same trees as PDF/UA documents, one in TAGGED_SHARE: every content drawn is tagged or an artifact (else
  # drawing raises), and each page's marked content is balanced and mapped back to its elements.
  def test_random_box_trees_tagged_mark_their_content_on_every_page
    skip CORPUS_MISSING_MESSAGE unless File.directory?(TAGGED_FONT_DIRECTORY)

    generator = LayoutTrees.new(SEED)
    sources = Array.new(CASES) { generator.document }.each_slice(TAGGED_SHARE).map(&:first)
    failures = sources.each_with_index.filter_map do |source, index|
      tagged_source = tagged(source)
      problem = begin
        PdfObjects.new(eval(tagged_source, binding, "tree.rb").to_s).marked_content_problem # rubocop:disable Security/Eval
      rescue Prawn::Errors::CannotFit
        nil
      rescue Prawn::Errors::PdfUaViolation => exception
        exception.message
      end
      next unless problem

      path = File.join(DIRECTORY, format("tagged_tree_%04d.rb", index))
      FileUtils.mkdir_p(DIRECTORY)
      File.write(path, tagged_source)
      "#{path}: #{problem}"
    end

    assert_empty failures, "seed #{SEED}"
  end

  # The same trees with debug: true, one in TAGGED_SHARE: the text is where it is without the overlay, and every
  # outline is on a page of the document, within its margins and no higher than it is placed.
  def test_random_box_trees_debugged_keep_their_text_and_outline_within_the_margins
    generator = LayoutTrees.new(SEED)
    sources = Array.new(CASES) { generator.document }.each_slice(TAGGED_SHARE).map(&:last)
    failures = sources.each_with_index.filter_map do |source, index|
      problem = debug_problem(source)
      next unless problem

      path = File.join(DIRECTORY, format("debugged_tree_%04d.rb", index))
      FileUtils.mkdir_p(DIRECTORY)
      File.write(path, source)
      "#{path}: #{problem}"
    end

    assert_empty failures, "seed #{SEED}"
  end

  # The same trees written as they are built, one in STREAMED_SHARE: the same paths and glyphs, page by page.
  def test_random_box_trees_streamed_give_the_same_pages
    generator = LayoutTrees.new(SEED)
    sources = Array.new(CASES) { generator.document }.each_slice(STREAMED_SHARE).map { _1[1] }.compact
    failures = sources.each_with_index.filter_map do |source, index|
      buffered = begin
        eval(source, binding, "tree.rb").to_s # rubocop:disable Security/Eval
      rescue Prawn::Errors::CannotFit
        next
      end
      io = StringIO.new(+"".b)
      streamed_source = source.sub("Gamba.document(", "Gamba.document(to: io, ")
      eval(streamed_source, binding, "tree.rb") # rubocop:disable Security/Eval
      next if trace(buffered) == trace(io.string) && Gamba::PdfCheck.text_differences(buffered, io.string).empty?

      path = File.join(DIRECTORY, format("streamed_tree_%04d.rb", index))
      FileUtils.mkdir_p(DIRECTORY)
      File.write(path, streamed_source)
      "#{path}: the pages differ from the tree's written once built"
    end

    assert_empty failures, "seed #{SEED}"
  end

  private

  def debug_problem(source)
    plain = begin
      eval(source, binding, "tree.rb").to_s # rubocop:disable Security/Eval
    rescue Prawn::Errors::CannotFit
      return
    end
    document = eval(source.sub("Gamba.document(", "Gamba.document(debug: true, "), binding, "tree.rb") # rubocop:disable Security/Eval
    pdf = document.to_s
    return "the text moves with debug: true" unless trace(pdf).map(&:last) == trace(plain).map(&:last)

    prawn = document.prawn
    left, bottom, right, top = margin_box(prawn)
    prawn.debug_overlay.instance_variable_get(:@outlines).each do |page, outlines|
      number = prawn.pages.index { _1.equal?(page) }
      return "an outline on a page not in the document" unless number

      outline = outlines.find do |x, y, width, height|
        height.negative? || width.negative? || x < left - TOLERANCE || x + width > right + TOLERANCE || y > top + TOLERANCE || y - height < bottom - TOLERANCE
      end
      return "page #{number + 1}: the outline #{outline.map { _1.round(2) }} leaves the margins #{[left, bottom, right, top]}" if outline
    end
    nil
  rescue Prawn::Errors::CannotFit => exception
    "debug: true raises what the plain document does not: #{exception.message}"
  end

  # PDF/UA embeds its fonts: DejaVu Sans stands in for Helvetica, in texts and SVGs. Its headings skip no level:
  # all are h1. One stack in three is an artifact, decorations and all.
  def tagged(source)
    stacks = 0
    source.gsub(/role: :h\d/, "role: :h1").gsub("sans-serif", "DejaVu").gsub(".stack(") { ((stacks += 1) % 3).zero? ? ".stack(role: :artifact, " : _1 }.sub("Gamba.document(", %{Gamba.document(pdf: :ua, lang: "en", info: {Title: "Tree"}, })
      .sub("do |document|\n", %(do |document|\n  document.register_font "DejaVu", normal: "#{TAGGED_FONT_DIRECTORY}/DejaVuSans.ttf", bold: "#{TAGGED_FONT_DIRECTORY}/DejaVuSans-Bold.ttf"\n  document.style :default, font: "DejaVu"\n))
  end

  def problem(source)
    KeptStacks.recorded = []
    KeptStacks.repeated = []
    document = eval(source, binding, "tree.rb") # rubocop:disable Security/Eval
    pdf = document.to_s
    kept = KeptStacks.recorded
    repeated = KeptStacks.repeated
    KeptStacks.recorded = nil
    KeptStacks.repeated = nil
    return "rendered twice, the bytes differ" unless eval(source, binding, "tree.rb").to_s == pdf # rubocop:disable Security/Eval

    pages = trace(pdf)
    margins = margin_box(document.prawn)
    pages.each_with_index do |(paths, runs), page_index|
      outside = (paths + runs.map(&:last)).find { |box| !inside?(box, margins) }
      return "page #{page_index + 1}: #{outside.map { _1.round(2) }} leaves the margins #{margins}" if outside

      overlap = runs.combination(2).find { |(_, first), (_, second)| overlap?(first, second) }
      return "page #{page_index + 1}: #{overlap.map(&:first).inspect} overlap" if overlap
    end
    split_kept_stack(kept, repeated, pages)
  rescue Prawn::Errors::CannotFit
    :refused
  ensure
    KeptStacks.recorded = nil
    KeptStacks.repeated = nil
  end

  def split_kept_stack(kept, repeated, pages)
    page_numbers_by_id = Hash.new { |hash, id| hash[id] = [] }
    pages.each_with_index do |(_paths, runs), page_index|
      runs.each { |text, _box| text.scan(/\b[tc]\d{4}\b/) { page_numbers_by_id[_1] |= [page_index + 1] } }
    end
    kept.each do |fits, ids|
      page_numbers = (ids - repeated).flat_map { page_numbers_by_id[_1] }.uniq.sort
      return "a stack kept together, fitting a page, is split over pages #{page_numbers}: #{ids.first(5)}" if fits && page_numbers.size > 1
    end
    nil
  end

  # Each page as [path bounds, [text, glyph box] for each run of glyphs on one baseline], in points, from MuPDF.
  def trace(pdf)
    output = Tempfile.create(["tree", ".pdf"]) do |file|
      file.binmode
      file.write(pdf)
      file.flush
      output, errors, status = Open3.capture3("mutool", "trace", file.path, binmode: true)
      raise "mutool trace failed: #{errors}" unless status.success?

      output
    end
    output.split("<page ").drop(1).map { |page| [paths(page), runs(page)] }
  end

  # A stroke is centred on its path: half its width may reach past the margins, as Prawn's table borders do.
  def paths(page)
    to_page = to_page(page)
    page.scan(%r{<(fill|stroke)_path([^>]*)>(.*?)</\1_path>}m).map do |kind, attributes, body|
      scale, place = to_page.call(attributes)
      points = body.scan(/x="([-\d.]+)" y="([-\d.]+)"/).map { |x, y| place.call(Float(x), Float(y)) }
      xs, ys = points.transpose
      reach = (kind == "stroke") ? Float(attributes[/linewidth="([\d.]+)"/, 1]) * scale / 2 : 0
      [xs.min + reach, ys.min + reach, xs.max - reach, ys.max - reach]
    end
  end

  def runs(page)
    to_page = to_page(page)
    page.scan(%r{<(\w+)_text([^>]*)>(.*?)</\1_text>}m).flat_map do |_kind, attributes, spans|
      scale, place = to_page.call(attributes)
      spans.scan(%r{<span [^>]*trm="([-\d.]+)[^"]*"[^>]*>(.*?)</span>}m).flat_map do |size, body|
        size = Float(size) * scale
        glyphs = body.scan(/unicode="([^"]*)"[^>]*x="([-\d.]+)" y="([-\d.]+)" adv="([-\d.]+)"/)
        glyphs.chunk { |_, _, y, _| y }.map do |_y, line|
          left, baseline = place.call(Float(line.first[1]), Float(line.first[2]))
          right = place.call(Float(line.last[1]), Float(line.last[2])).first + (Float(line.last[3]) * size)
          text = line.map { |unicode, *| unicode.gsub("&quot;", '"').gsub("&amp;", "&") }.join
          [text, [left, baseline - (DESCENDER * size), right, baseline + (ASCENDER * size)]]
        end
      end
    end
  end

  # MuPDF writes the points of a path or a text as drawn, with the transform taking them to the page, its y axis
  # pointing down: [its scale, a function giving a point in points from the bottom left]. Boxes are only scaled and
  # moved, never turned.
  def to_page(page)
    page_height = Float(page[/mediabox="[-\d.]+ [-\d.]+ [-\d.]+ ([-\d.]+)"/, 1])
    lambda do |attributes|
      a, b, c, d, e, f = attributes[/transform="([^"]+)"/, 1].split.map { Float(_1) }
      [a.abs, ->(x, y) { [(a * x) + (c * y) + e, page_height - ((b * x) + (d * y) + f)] }]
    end
  end

  def margin_box(prawn)
    box = prawn.margin_box
    [box.absolute_left, box.absolute_bottom, box.absolute_right, box.absolute_top]
  end

  def inside?((left, bottom, right, top), (margin_left, margin_bottom, margin_right, margin_top))
    left >= margin_left - TOLERANCE && right <= margin_right + TOLERANCE && bottom >= margin_bottom - TOLERANCE && top <= margin_top + TOLERANCE
  end

  def overlap?(first, second)
    [first[2], second[2]].min - [first[0], second[0]].max > TOLERANCE && [first[3], second[3]].min - [first[1], second[1]].max > TOLERANCE
  end
end
