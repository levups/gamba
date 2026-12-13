# frozen_string_literal: true

# A masked SVG drawn again on every page by a dynamic repeater: Prawn names its ExtGState on the first page only, so
# readers draw the later pages without the mask; Gamba names it on each page that draws it.
repeat(:all, dynamic: true) do
  svg <<~SVG, at: [bounds.left, bounds.top], width: 40
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">
      <defs><mask id="half"><rect width="5" height="10" fill="white"/></mask></defs>
      <rect width="10" height="10" fill="red" mask="url(#half)"/>
    </svg>
  SVG
end
3.times do |index|
  start_new_page unless index.zero?
  move_down 50
  text "Alice, page #{index + 1}", size: 24
end
