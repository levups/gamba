# frozen_string_literal: true

# A nested <svg> whose viewBox holds three numbers: Gamba reads the missing one as 0, as prawn-svg reads a viewBox of
# words, and skips this viewport without a size with a warning.
svg <<~SVG, width: bounds.width
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50">
    <rect x="5" y="5" width="90" height="40" fill="#4a7"/>
    <svg viewBox="0 0 10">
      <rect width="5" height="5" fill="#e33"/>
    </svg>
  </svg>
SVG
