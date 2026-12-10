# frozen_string_literal: true

# Wrapped text with character spacing under each alignment, and a word broken between its letters: Prawn measures
# each word without the spacing after its last letter, so its lines run past the right edge of their box, or past
# the left one aligned right; Gamba keeps them inside.
alice = "Alice was beginning to get very tired of sitting by her sister on the bank, and of having nothing to do: " \
  "once or twice she had peeped into the book her sister was reading, but it had no pictures or conversations in it."
[[:left, 1], [:center, 1], [:right, 1.5], [:justify, 1], [:right, -0.5]].each_with_index do |(align, spacing), index|
  top = bounds.top - (index * 110)
  stroke_rectangle [0, top], 200, 100
  text_box alice, at: [0, top], width: 200, height: 100, align:, character_spacing: spacing, size: 10
end
stroke_rectangle [260, bounds.top], 200, 100
text_box "Alice" * 20, at: [260, bounds.top], width: 200, height: 100, character_spacing: 2, size: 10
stroke_rectangle [260, bounds.top - 110], 200, 100
text_box "<font character_spacing='3'>#{alice.sub("by her sister", '\0</font>')}", at: [260, bounds.top - 110], width: 200,
  height: 100, character_spacing: 1, size: 10, inline_format: true
