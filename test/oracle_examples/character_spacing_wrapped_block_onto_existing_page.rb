# frozen_string_literal: true

# Text with character spacing, rotated at the foot of a page: Prawn fits it on one line, Gamba wraps it on two, so the
# rotated block flows onto the next page, which exists already, and ends there with fewer states than it saved.
alice = "Alice was beginning to get very tired of sitting by her sister on the bank, and of having nothing to do"
start_new_page
go_to_page(1)
move_down(bounds.height - 20)
rotate(2, origin: [0, cursor]) do
  text alice.split.first(17).join(" "), character_spacing: 2
end
