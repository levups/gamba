# frozen_string_literal: true

# Repeated and reflected gradients whose transform flattens them to a line: a horizontal line stroked with a gradient
# sized on its bounding box, which has no height, and a gradient scaled to nothing. Gamba paints them as padded ones,
# which leave nothing on the page, where prawn-svg raised the matrix gem's ErrNotRegular; the rectangle's border draws.
svg <<~SVG, width: bounds.width
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50">
    <defs>
      <linearGradient id="stripes" spreadMethod="repeat" x2="0.2">
        <stop offset="0" stop-color="#4a7"/><stop offset="1" stop-color="#246"/>
      </linearGradient>
      <linearGradient id="flat" spreadMethod="reflect" gradientUnits="userSpaceOnUse" gradientTransform="scale(0)" x1="0" y1="0" x2="20" y2="0">
        <stop offset="0" stop-color="#e33"/><stop offset="1" stop-color="#a47"/>
      </linearGradient>
    </defs>
    <line x1="5" y1="10" x2="95" y2="10" stroke="url(#stripes)" stroke-width="4"/>
    <rect x="5" y="20" width="90" height="25" fill="url(#flat)" stroke="#333"/>
  </svg>
SVG
