# frozen_string_literal: true

# Four SVG charts on two pages: a stylesheet of classes, ids, attribute selectors and !important, inline styles,
# nested transforms and gradients. Not one of bench/documents: measure Gamba before and after an SVG change with
# `bundle exec ruby [--yjit] -Ilib bench/run.rb bench/svg/drawing.rb 20`, and Prawn with prawn-svg from oracle/Gemfile.
# Gamba loads its SVG support on first use, without prawn-svg's file name.
require "prawn-svg" unless defined?(Gamba)

style = <<~CSS
  /* Chart colours, by series then by state */
  svg { font-family: Helvetica, sans-serif; }
  .axis line, .axis path { stroke: #333; stroke-width: 0.5; }
  .grid line { stroke: #ccc; stroke-dasharray: 2 2; }
  .bar { fill: url(#shade); stroke: #246; stroke-width: 0.25 }
  .bar.alice { fill: #4a7; }
  .bar.bob { fill: #a47 !important; }
  g.series > .bar:first-child { stroke-width: 1; }
  rect[data-flag="peak"] { fill: #e33; }
  rect[data-flag^="low"] { opacity: 0.5; }
  #legend text { font-size: 8px; fill: #222; }
  #legend rect + text { font-weight: bold; }
  @media print { .grid line { stroke: #ddd; } }
  .label { font-size: 6px; text-anchor: middle; fill: #555; }
  .title { font-size: 14px; font-weight: bold; }
CSS

bars = Array.new(48) do |index|
  height = 20 + ((index * 37) % 140)
  flag = if height > 150
    "peak"
  elsif height < 40
    "low-#{index}"
  else
    "none"
  end
  series = %w[alice bob carol][index % 3]
  %(<g class="series" transform="translate(#{20 + (index * 9)}, 0)">) +
    %(<rect class="bar #{series}" data-flag="#{flag}" x="0" y="#{180 - height}" width="7" height="#{height}" style="stroke-opacity: 0.8"/>) +
    %(<text class="label" x="3.5" y="190" transform="rotate(-45 3.5 190)">#{series} #{index}</text></g>)
end.join

grid = Array.new(10) { |index| %(<line x1="20" x2="460" y1="#{180 - (index * 16)}" y2="#{180 - (index * 16)}"/>) }.join

legend = %w[alice bob carol].each_with_index.map do |name, index|
  %(<rect class="bar #{name}" x="#{360 + (index * 40)}" y="10" width="6" height="6"/><text x="#{368 + (index * 40)}" y="16">#{name}</text>)
end.join

drawing = <<~SVG
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 480 220">
    <style>#{style}</style>
    <defs><linearGradient id="shade" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#9bd"/><stop offset="1" stop-color="#357"/></linearGradient></defs>
    <text class="title" x="20" y="16">Weekly posts by author</text>
    <g class="grid">#{grid}</g>
    <g class="axis" transform="matrix(1 0 0 1 0 0)"><line x1="20" y1="180" x2="460" y2="180"/><path d="M20 20 V180"/></g>
    <g transform="scale(1, 1) skewX(0)">#{bars}</g>
    <g id="legend">#{legend}</g>
  </svg>
SVG

2.times do |page|
  start_new_page unless page.zero?
  2.times { svg drawing, width: bounds.width }
end
