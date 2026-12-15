require "digest"
require "rubygems/package"
require "stringio"
require "zlib"
require "support/app_server"

# Cabby's releases repository as GitHub serves its release files, on a local port: one archive
# per version and target holding a `cabby` script, and SHA256SUMS. The script prints its version for
# `--version`; otherwise it prints its pid and arguments, one per line, and exits.
class FakeReleases
  TARGETS = %w[x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu
               x86_64-apple-darwin aarch64-apple-darwin].freeze

  SCRIPT = <<~SH.freeze
    #!/bin/sh
    if [ "$1" = "--version" ]; then echo "cabby %<version>s (fake)"; exit 0; fi
    echo "pid $$"
    for arg in "$@"; do echo "arg $arg"; done
  SH

  attr_reader :requests

  # `checksums` replaces the digests SHA256SUMS lists, by file name; nil leaves the file out.
  def initialize(versions, checksums: {})
    @versions = versions
    @checksums = checksums
    @requests = []
    @files = versions.to_h { |version| [version, files(version)] }
    @server = AppServer.new(method(:call)).start
  end

  def url = "http://127.0.0.1:#{@server.port}"

  # The repository's tags, as `git ls-remote` would list them.
  def tags = @versions.map { |version| "v#{version}" }

  def stop = @server.stop

  def call(env)
    path = env["PATH_INFO"]
    @requests << path
    # GitHub answers a download with a redirect to where the file is.
    if (asset = path[%r{\A/releases/download/(.+)\z}, 1]) then [302, { "location" => "#{url}/objects/#{asset}" }, []]
    elsif (match = path.match(%r{\A/objects/v([^/]+)/(.+)\z})) then file(@files.dig(*match.captures))
    else not_found
    end
  end

  private

  def files(version)
    tarball = archive(format(SCRIPT, version: version))
    archives = TARGETS.to_h { |target| ["cabby-#{version}-#{target}.tar.gz", tarball] }
    sums = archives.filter_map do |name, data|
      digest = @checksums.fetch(name) { Digest::SHA256.hexdigest(data) }
      "#{digest}  #{name}\n" if digest
    end
    archives.merge("SHA256SUMS" => sums.join)
  end

  def archive(script)
    tar = StringIO.new
    Gem::Package::TarWriter.new(tar) do |writer|
      writer.add_file_simple("README.md", 0o644, 6) { |io| io.write("readme") }
      writer.add_file_simple("cabby", 0o755, script.bytesize) { |io| io.write(script) }
    end
    gzip = StringIO.new
    Zlib::GzipWriter.wrap(gzip) { |gz| gz.write(tar.string) }
    gzip.string
  end

  def file(data) = data ? [200, { "content-type" => "application/octet-stream" }, [data]] : not_found

  def not_found = [404, { "content-type" => "text/plain" }, ["Not Found"]]
end
