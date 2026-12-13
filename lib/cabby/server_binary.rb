require "digest"
require "fileutils"
require "net/http"
require "open3"
require "rbconfig"
require "stringio"
require "cabby/rails/version"

module Cabby
  # The prebuilt Cabby server in a directory (bin/dist for bin/cabby): installed from Cabby's
  # GitHub releases when missing or of another version than the pinned one, and verified
  # against the release's SHA256SUMS first. A full version is downloaded from fixed addresses;
  # a pinned "0.6" takes the latest 0.6.x tag of the repository (git ls-remote) and is
  # satisfied by any installed 0.6.x. No API, so no rate limit. The Ruby standard library
  # alone: bin/cabby loads this file, not Rails.
  class ServerBinary
    class Error < StandardError; end

    # The releases repository: files at <repository>/releases/download/v<version>/<file>, tags
    # for git. CABBY_RELEASES_URL replaces it (a mirror that serves the same paths, or tests).
    RELEASES_URL = "https://github.com/cabbyhq/cabby-releases".freeze
    # The tag of a stable release; v0.6.0-rc.1 is not one.
    STABLE_TAG = /\Av(\d+\.\d+\.\d+)\z/
    INSTALL_DOCS = "https://docs.cabbyhq.com/install".freeze
    VERSION_FORMAT = /\A\d+(\.\d+){0,2}\z/
    REDIRECTS = 5

    # Runs the server for bin/cabby: installs it if needed, then replaces this process with it,
    # so the server gets every argument and every signal.
    def self.exec(dir, version, args)
      path = new(dir, version).path
      # [path, path]: the path is never read as a command line, even with no arguments.
      Kernel.exec([path, path], *args)
    rescue Error, SystemCallError => e
      abort "bin/cabby: #{e.message}"
    end

    # The tags of a git repository, from `git ls-remote`. After `--`, the repository is read as
    # an address, whatever it looks like.
    def self.git_tags(repository)
      output, status = Open3.capture2e({ "GIT_TERMINAL_PROMPT" => "0" }, "git", "ls-remote", "--tags", "--refs",
                                       "--", repository, stdin_data: "")
      raise Error, cannot_list(output.strip.lines.last&.strip) unless status.success?

      output.scan(%r{\trefs/tags/(.+)$}).flatten
    rescue Errno::ENOENT
      raise Error, cannot_list("git is not installed")
    end

    def self.cannot_list(why)
      "could not list the Cabby releases (#{why}): pin a full version such as " \
        "#{Cabby::Rails::SERVER_VERSION} in bin/cabby"
    end
    private_class_method :cannot_list

    # `list_tags` takes the repository address and returns its tag names.
    def initialize(dir, version, platform: RbConfig::CONFIG.values_at("host_cpu", "host_os"),
                   releases_url: ENV.fetch("CABBY_RELEASES_URL", RELEASES_URL),
                   list_tags: ServerBinary.method(:git_tags))
      @dir = dir
      @version = version.to_s
      @platform = platform
      @releases_url = releases_url.delete_suffix("/")
      @list_tags = list_tags
    end

    def executable = File.join(@dir, "cabby")

    # The executable, installed first unless it is there in the pinned version.
    def path
      install unless matches?(installed_version)
      executable
    end

    # The release name for this platform, or nil where Cabby has no prebuilt server.
    def target
      cpu, os = @platform
      if os.include?("darwin")
        "aarch64-apple-darwin" if cpu.match?(/\A(arm64|aarch64)\z/)
      elsif os.match?(/\Alinux(-gnu)?\z/)
        { "x86_64" => "x86_64-unknown-linux-gnu", "amd64" => "x86_64-unknown-linux-gnu",
          "aarch64" => "aarch64-unknown-linux-gnu", "arm64" => "aarch64-unknown-linux-gnu" }[cpu]
      end
    end

    # The version the installed executable reports, or nil.
    def installed_version
      return unless File.executable?(executable)

      IO.popen([executable, "--version"], err: File::NULL, &:read)[/\Acabby (\S+)/, 1]
    rescue SystemCallError
      nil
    end

    private

    def matches?(installed)
      !installed.nil? && (installed == @version || installed.start_with?("#{@version}."))
    end

    def install
      unless @version.match?(VERSION_FORMAT)
        pinned = Cabby::Rails::SERVER_VERSION
        minor = pinned[/\A\d+\.\d+/]
        raise Error, "#{@version.inspect} is not a Cabby version (such as #{pinned}, or #{minor} for the " \
                     "latest #{minor}.x)"
      end
      raise Error, unsupported unless target

      version = resolve
      archive = "cabby-#{version}-#{target}.tar.gz"
      warn "Installing Cabby #{version} (#{target}) in #{@dir}"
      data = download(version, archive)
      verify(archive, data, download(version, "SHA256SUMS"))
      put(unpack(data))
    end

    def unsupported
      "there is no prebuilt Cabby server for #{@platform.join("-")}: install the server another way " \
        "(#{INSTALL_DOCS}: the Docker image, or a build from source) and run `cabby` in place of bin/cabby."
    end

    # The full version, or the latest stable one a partial version starts.
    def resolve
      return @version if @version.count(".") == 2

      versions = @list_tags.call(@releases_url).filter_map { |tag| tag[STABLE_TAG, 1] }
      versions.select { |version| matches?(version) }.max_by { |version| Gem::Version.new(version) } or
        raise Error, "there is no Cabby release #{@version}"
    end

    def download(version, name)
      response = fetch(URI("#{@releases_url}/releases/download/v#{version}/#{name}"))
      raise Error, "there is no Cabby release #{version} (no #{name})" if response.is_a?(Net::HTTPNotFound)

      body(response)
    end

    # The response to a GET, after the redirects GitHub answers downloads with. An https
    # download stays on https.
    def fetch(uri, redirects = REDIRECTS)
      response = get(uri)
      return response unless response.is_a?(Net::HTTPRedirection)
      raise Error, "too many redirects from #{uri}" if redirects.zero?

      location = redirect_location(uri, response)
      if uri.scheme == "https" && location.scheme != "https"
        raise Error, "could not download #{uri}: it redirects to #{location}, which is not https"
      end

      fetch(location, redirects - 1)
    rescue SystemCallError, IOError, Timeout::Error, SocketError, OpenSSL::SSL::SSLError => e
      raise Error, "could not download #{uri}: #{e.message}"
    end

    def redirect_location(uri, response)
      location = response["location"] or raise Error, "could not download #{uri}: a redirect with no Location"

      uri + location
    rescue URI::Error
      raise Error, "could not download #{uri}: a redirect to #{location.inspect}, which is not an address"
    end

    def get(uri)
      request = Net::HTTP::Get.new(uri, "User-Agent" => "cabby-rails/#{Cabby::Rails::VERSION}")
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 10,
                                          read_timeout: 60) { |http| http.request(request) }
    end

    def body(response)
      return response.body if response.is_a?(Net::HTTPSuccess)

      raise Error, "could not download #{response.uri}: HTTP #{response.code}"
    end

    def verify(archive, data, sums)
      expected = sums.lines.map(&:split).find { |_, name| name&.delete_prefix("*") == archive }&.first
      raise Error, "SHA256SUMS does not list #{archive}" unless expected
      return if Digest::SHA256.hexdigest(data) == expected.downcase

      raise Error, "#{archive} does not match its checksum in SHA256SUMS: not installed"
    end

    # The `cabby` executable at the root of a release archive.
    def unpack(data)
      require "rubygems/package"
      require "zlib"
      Zlib::GzipReader.wrap(StringIO.new(data)) do |gzip|
        Gem::Package::TarReader.new(gzip).each do |entry|
          return entry.read if entry.file? && entry.full_name.delete_prefix("./") == "cabby"
        end
      end
      raise Error, "the release archive holds no cabby executable"
    end

    # Writes the executable next to its final place, then moves it there in one step, so a
    # running server or a concurrent start never sees half a file.
    def put(binary)
      FileUtils.mkdir_p(@dir)
      partial = "#{executable}.#{Process.pid}.tmp"
      File.binwrite(partial, binary)
      File.chmod(0o755, partial)
      File.rename(partial, executable)
    ensure
      FileUtils.rm_f(partial) if partial
    end
  end
end
