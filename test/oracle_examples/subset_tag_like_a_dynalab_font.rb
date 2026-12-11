# frozen_string_literal: true

# Found by the fuzz: these glyphs hash to the subset tag DFEXZZ, and MuPDF takes a font named DF… for a DynaLab one
# and forces its hinting, which shrinks a glyph's box to its baseline: on the page's top edge, it was no longer read.
font "#{CACHE_DIRECTORY}/prawn/data/fonts/DejaVuSans.ttf"
draw_text "alice 3579Y", at: [0, bounds.top + 36], size: 20
