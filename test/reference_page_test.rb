# frozen_string_literal: true

require_relative "test_helper"
require_relative "../script/reference_docs"

# docs/reference.html is what script/reference_docs.rb writes from the code as it is: every method of
# test/contract/gamba.yml has its entry, every example runs, and each image is named after what its example draws now.
class ReferencePageTest < Minitest::Test
  def test_every_method_of_the_contract_has_its_entry
    assert_empty ReferenceDocs.new.problems
  end

  def test_the_page_and_its_images_are_up_to_date
    skip CORPUS_MISSING_MESSAGE unless File.directory?(ReferenceDocs::DATA_DIRECTORY)
    skip "rouge, in the Gemfile's development group, highlights the page's examples" unless rouge?

    assert_empty ReferenceDocs.new.stale, "run bundle exec rake docs:reference"
  end

  private

  def rouge?
    require "rouge"
    true
  rescue LoadError
    false
  end
end
