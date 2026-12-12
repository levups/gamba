# frozen_string_literal: true

# The line a box cannot hold goes back to the text for the next box. Prawn gives it back without its soft hyphens, so
# the next box breaks its words between any two letters; Gamba gives it back as it was, and breaks them at a soft hyphen.
excess = text_box "Alice\nEx­tra­or­di­nary con­ver­sa­tions", at: [0, bounds.top], width: 120, height: 16
text_box excess, at: [0, bounds.top - 40], width: 60
