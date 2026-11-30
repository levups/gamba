# frozen_string_literal: true

# A stylesheet importing a URL Addressable cannot write back: Gamba warns and draws the rest.
svg <<~SVG, width: bounds.width
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50">
    <style>@import "./alice:sheet.css"; rect { fill: #4a7 }</style>
    <rect x="5" y="5" width="90" height="40"/>
  </svg>
SVG
