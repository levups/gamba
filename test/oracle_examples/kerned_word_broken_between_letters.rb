# frozen_string_literal: true

# Words wider than their box, broken between their letters: Prawn measures the letters one at a time, unkerned, but
# draws them kerned, so pairs kerned apart, as "ry" and "rt" in Helvetica, run past the right edge of their box;
# Gamba keeps them inside. Unkerned, the same words break where Prawn breaks them.
[["nary", 19.6, true], ["ordinary", 19.6, true], ["rt" * 12, 50, true], ["rt" * 12, 50, false]].each_with_index do |(text, width, kerning), index|
  top = bounds.top - (index * 90)
  stroke_rectangle [0, top], width, 80
  text_box text, at: [0, top], width:, height: 80, size: 10, kerning:
end
