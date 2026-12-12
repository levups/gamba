# frozen_string_literal: true

# A nested <svg> of zero width holding a length in percent: Gamba resolves it against the empty viewport, which clips it away, and draws the rest.
svg <<~SVG, width: bounds.width
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50">
    <rect x="5" y="5" width="90" height="40" fill="#4a7"/>
    <svg width="0" height="50">
      <circle cx="25" cy="25" r="10%" fill="#e33"/>
    </svg>
  </svg>
SVG
