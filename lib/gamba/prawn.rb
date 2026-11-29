# frozen_string_literal: true

# require "gamba/prawn": Prawn's API under Prawn's names, for code written for Prawn, prawn-table and prawn-svg. The
# engine's modules become the top-level Prawn and PDF, Prawn::Document, Prawn::Table and Prawn::SVG among them.
# require "gamba" alone keeps them under Gamba::Prawn and Gamba::PDF, next to the prawn gem if a bundle has it.

if Gem.loaded_specs.key?("prawn") || (defined?(::Prawn) && !(defined?(::Gamba::Prawn) && ::Prawn.equal?(::Gamba::Prawn)))
  raise LoadError, "require \"gamba/prawn\" gives Gamba Prawn's names, which the prawn gem in your bundle holds: " \
    "remove prawn (and prawn-table, prawn-svg) from your Gemfile, or use Gamba through Gamba::Prawn"
end

if defined?(::Gamba::Prawn)
  # Gamba is loaded already, under its own names: Prawn and PDF are those modules from now on, their classes
  # named Gamba::Prawn::Document and so on.
  Prawn = Gamba::Prawn unless defined?(::Prawn)
  if !defined?(::PDF)
    PDF = Gamba::PDF
  elsif !::PDF.equal?(Gamba::PDF)
    # Another gem's PDF namespace, pdf-reader's: pdf-core's names go into it.
    ::PDF::Core = Gamba::PDF::Core unless ::PDF.const_defined?(:Core, false)
  end
else
  module Gamba
    @prawn_names = true
  end
  require "gamba"
end
