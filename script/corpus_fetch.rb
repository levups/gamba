# frozen_string_literal: true

require "digest"
require "fileutils"
require "net/http"
require "tmpdir"
require "yaml"

CACHE_DIRECTORY = File.expand_path("../corpus/cache", __dir__)

def download(url, destination)
  response = Net::HTTP.get_response(URI(url))
  response = Net::HTTP.get_response(URI(response["location"])) while response.is_a?(Net::HTTPRedirection)
  response.value
  File.binwrite(destination, response.body)
end

# Files downloaded one by one, each checked against its SHA-256, into one directory.
def fetch_files(name, source, directory)
  stamp = File.join(directory, ".files")
  digests = source.fetch("files").to_a.join("\n")
  return puts("#{name}: up to date") if File.exist?(stamp) && File.read(stamp) == digests

  Dir.mktmpdir do |download_directory|
    source.fetch("files").each do |path, sha256|
      destination = File.join(download_directory, File.basename(path))
      download(URI.join(source.fetch("url"), path).to_s, destination)
      actual = Digest::SHA256.file(destination).hexdigest
      abort "#{name}: #{path} has SHA-256 #{actual}, the manifest says #{sha256}" unless actual == sha256
    end
    # Replaced only once every file is checked; a run cut short here leaves no stamp, and the next one fetches again.
    FileUtils.rm_rf(directory)
    FileUtils.mkdir_p(directory)
    FileUtils.mv(Dir[File.join(download_directory, "*")], directory)
  end
  File.write(stamp, digests)
  puts "#{name}: #{source.fetch("url")}"
end

YAML.load_file(File.expand_path("../corpus/manifest.yml", __dir__)).each do |name, source|
  directory = File.join(CACHE_DIRECTORY, name)
  next fetch_files(name, source, directory) if source.key?("files")

  stamp = File.join(directory, ".commit")
  next puts("#{name}: up to date") if File.exist?(stamp) && File.read(stamp) == source.fetch("commit")

  Dir.mktmpdir do |download_directory|
    archive = File.join(download_directory, "source.tar.gz")
    download("https://codeload.github.com/#{source.fetch("repository")}/tar.gz/#{source.fetch("commit")}", archive)
    system("tar", "-xzf", archive, "-C", download_directory, "--strip-components=1", exception: true)

    FileUtils.rm_rf(directory)
    FileUtils.mkdir_p(directory)
    source.fetch("keep").each { FileUtils.mv(File.join(download_directory, _1), directory) }
  end
  File.write(stamp, source.fetch("commit"))
  puts "#{name}: #{source.fetch("commit")}"
end
