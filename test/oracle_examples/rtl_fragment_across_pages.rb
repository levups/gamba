# frozen_string_literal: true

# A right-to-left fragment that goes on to the next page: there it must read as written, not reversed twice.
move_down bounds.height - 30
formatted_text [{text: "abcd efgh ijkl mnop qrst uvwx yzab cdef ghij klmn opqr stuv " * 4, direction: :rtl}], align: :justify
