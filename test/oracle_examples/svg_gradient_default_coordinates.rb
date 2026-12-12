# frozen_string_literal: true

# userSpaceOnUse gradients that leave coordinates out: Gamba gives them SVG's defaults, resolved against the viewport,
# where prawn-svg wrote null into the shading's /Coords.
svg <<~SVG, width: bounds.width
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100">
    <defs>
      <linearGradient id="linear" gradientUnits="userSpaceOnUse" y2="100">
        <stop offset="0" stop-color="#4a7"/>
        <stop offset="1" stop-color="#e33"/>
      </linearGradient>
      <radialGradient id="radial" gradientUnits="userSpaceOnUse" r="40">
        <stop offset="0" stop-color="#fd3"/>
        <stop offset="1" stop-color="#36c"/>
      </radialGradient>
    </defs>
    <rect x="0" y="0" width="200" height="45" fill="url(#linear)"/>
    <rect x="0" y="55" width="200" height="45" fill="url(#radial)"/>
  </svg>
SVG
