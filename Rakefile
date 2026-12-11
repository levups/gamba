# frozen_string_literal: true

require "rake/testtask"

Rake::TestTask.new(:test) do |task|
  task.libs << "lib" << "test"
  task.test_files = FileList["test/*_test.rb"]
end

# Rails in a process of its own: its core extensions would otherwise change the Ruby the other tests run on.
Rake::TestTask.new("test:rails") do |task|
  task.libs << "lib" << "test"
  task.test_files = FileList["test/rails/*_test.rb"]
end
task test: "test:rails"
task default: :test

namespace :corpus do
  desc "Download the sources pinned in corpus/manifest.yml into corpus/cache"
  task :fetch do
    ruby "script/corpus_fetch.rb"
  end
end

desc "Compare Gamba with Prawn on bench/documents, one native block on bench/mixed, and Gamba's own API untagged and tagged on bench/native, into docs/benchmarks.json"
task :bench do
  ruby "bench/compare.rb"
end

desc "Time Gamba.combine merging 500 one-page labels, and its peak memory, without JIT and with YJIT"
task "bench:combine" do
  ruby "bench/combine.rb"
end

namespace :docs do
  desc "Highlight the code blocks of docs/*.html with Rouge"
  task :highlight do
    ruby "script/highlight_docs.rb"
  end

  desc "Fail if a code block of docs/*.html is not highlighted"
  task "highlight:check" do
    ruby "script/highlight_docs.rb", "--check"
  end

  desc "Write docs/reference.html and its images from script/reference.yml and the code"
  task :reference do
    ruby "-Ilib", "script/reference_docs.rb"
  end

  desc "Fail if docs/reference.html or one of its images is out of date"
  task "reference:check" do
    ruby "-Ilib", "script/reference_docs.rb", "--check"
  end

  desc "Write docs/llms.txt and docs/llms-full.txt from docs/*.html and the README"
  task :llms do
    ruby "script/llms_docs.rb"
  end

  desc "Fail if docs/llms.txt or docs/llms-full.txt is out of date"
  task "llms:check" do
    ruby "script/llms_docs.rb", "--check"
  end
end

desc "Write sig/gamba.rbs from the contracts and the types in test/contract"
task :sig do
  ruby "script/signatures.rb"
end

desc "Check the guide's samples of Gamba's own API against sig/gamba.rbs, with Steep from gemfiles/steep.gemfile"
task :types do
  ruby "script/guide_types.rb"
  sh "steep", "check"
end
