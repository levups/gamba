# frozen_string_literal: true

# Calls the guide does not show, checked by Steep with its samples (bundle exec rake types).
class GuideSamples
  def options_beyond_the_guide
    document.table(lines, columns: {sku: {width: :fit, min_width: 40}, description: {}}, cell: {background: nil, border_color: %w[cccccc ffffff]})
    document.row(valign: :stretch, background: false) { |row| row.text "Alice", color: nil }
    document.stack(valign: :bottom, border_color: nil) { |stack| stack.text "Bob" }
    Gamba.combine([{pdf: cover, rotate: -90}, {pdf: report, rotate: 450}])
  end
end
