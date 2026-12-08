# frozen_string_literal: true

require_relative "test_helper"
require_relative "../script/reference_docs"

# docs/reference.html is what script/reference_docs.rb writes from the code as it is: every method of
# test/contract/gamba.yml has its entry, every example runs, and each image is named after what its example draws now.
class ReferencePageTest < Minitest::Test
  def setup
    skip CORPUS_MISSING_MESSAGE unless File.directory?(ReferenceDocs::DATA_DIRECTORY)
  end

  def test_the_page_and_its_images_are_up_to_date
    assert_empty ReferenceDocs.new.stale, "run bundle exec rake docs:reference"
  end
end
