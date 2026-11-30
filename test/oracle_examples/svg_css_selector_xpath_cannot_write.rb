# frozen_string_literal: true

# A selector naming an element "1", which no XPath can name: Gamba matches nothing with it and draws the rest.
svg <<~SVG, width: bounds.width
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50">
    <style>1 { fill: #e33 } rect { fill: #4a7 }</style>
    <rect x="5" y="5" width="90" height="40"/>
  </svg>
SVG
