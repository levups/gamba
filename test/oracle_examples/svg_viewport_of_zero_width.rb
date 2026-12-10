# frozen_string_literal: true

# A nested <svg> of zero width whose overflow is visible: Gamba skips it with a warning, where prawn-svg drew what it
# holds.
svg <<~SVG, width: bounds.width
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50">
    <rect x="5" y="5" width="90" height="40" fill="#4a7"/>
    <svg width="0" height="50" overflow="visible">
      <rect x="20" y="10" width="30" height="30" fill="#e33"/>
    </svg>
  </svg>
SVG
