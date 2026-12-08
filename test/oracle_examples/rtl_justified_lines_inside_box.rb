# frozen_string_literal: true

# A justified right-to-left paragraph: each line but the last must span the box from its left edge to its right edge.
font "#{CACHE_DIRECTORY}/prawn/data/fonts/DejaVuSans.ttf"
bounding_box([0, cursor], width: 200) do
  text "שלום עולם זהו טקסט ארוך למדי שנכתב כדי לבדוק יישור " * 3, align: :justify, direction: :rtl
end
