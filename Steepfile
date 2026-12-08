# frozen_string_literal: true

# The samples of docs/guide.html written with Gamba's own API, checked against sig/gamba.rbs:
#   BUNDLE_GEMFILE=gemfiles/steep.gemfile bundle exec rake types
target :guide do
  signature "sig", "test/types"
  check "tmp/types", "test/types"
  library "openssl", "date"
  # The samples are methods of GuideSamples only to be checked one by one.
  configure_code_diagnostics { |diagnostics| diagnostics[Steep::Diagnostic::Ruby::UndeclaredMethodDefinition] = nil }
end
