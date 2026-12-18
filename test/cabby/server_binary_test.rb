require "test_helper"
require "open3"
require "tmpdir"
require "cabby/server_binary"
require "support/fake_releases"

# What bin/cabby does before it runs the server: installs the pinned release in bin/dist,
# verified against SHA256SUMS, and nothing more once it is there.
class ServerBinaryTest < Minitest::Test
  APPLE_SILICON = %w[arm64 darwin25].freeze

  def setup
    @dir = File.join(Dir.mktmpdir("cabby-dist"), "bin", "dist")
    @listings = 0
    @stderr = $stderr
    $stderr = StringIO.new # what an install says
  end

  def teardown
    $stderr = @stderr
    @releases&.stop
    FileUtils.rm_rf(File.dirname(@dir, 2))
  end

  def test_the_version_this_release_was_tested_with
    assert_equal "0.10.0", Cabby::Rails::SERVER_VERSION
    template = File.read(File.expand_path("../../lib/generators/cabby/setup/templates/bin/cabby", __dir__))

    assert_includes template, %("#{Cabby::Rails::SERVER_VERSION}")
  end

  def test_installs_the_pinned_version_for_the_platform
    serve %w[0.5.7 0.5.8]

    path = binary("0.5.8").path

    assert_equal File.join(@dir, "cabby"), path
    assert File.executable?(path)
    assert_equal "cabby 0.5.8 (fake)\n", IO.popen([path, "--version"], &:read)
    assert_equal %w[/releases/download/v0.5.8/cabby-0.5.8-aarch64-apple-darwin.tar.gz
                    /objects/v0.5.8/cabby-0.5.8-aarch64-apple-darwin.tar.gz
                    /releases/download/v0.5.8/SHA256SUMS /objects/v0.5.8/SHA256SUMS], @releases.requests
    assert_equal 0, @listings, "a full version lists no releases"
    assert_includes $stderr.string, "Installing Cabby 0.5.8 (aarch64-apple-darwin) in #{@dir}"
    assert_equal ["cabby"], Dir.children(@dir), "only the binary is left"
  end

  def test_installs_the_intel_mac_archive
    serve %w[0.10.0]

    path = binary("0.10.0", platform: %w[x86_64 darwin23]).path

    assert_equal "cabby 0.10.0 (fake)\n", IO.popen([path, "--version"], &:read)
    assert_includes @releases.requests, "/releases/download/v0.10.0/cabby-0.10.0-x86_64-apple-darwin.tar.gz"
    assert_includes @releases.requests, "/releases/download/v0.10.0/SHA256SUMS"
  end

  def test_an_installed_binary_needs_no_network
    serve %w[0.5.8]
    binary("0.5.8").path
    @releases.stop
    @releases = nil

    assert_equal File.join(@dir, "cabby"), binary("0.5.8").path
  end

  def test_another_pinned_version_replaces_the_binary
    serve %w[0.5.7 0.5.8]
    binary("0.5.7").path

    path = binary("0.5.8").path

    assert_equal "cabby 0.5.8 (fake)\n", IO.popen([path, "--version"], &:read)
  end

  def test_a_partial_version_resolves_to_the_latest_patch_release
    serve %w[0.6.0 0.5.10 0.5.9 0.5.11-rc.1 0.4.2]

    path = binary("0.5").path

    assert_equal "cabby 0.5.10 (fake)\n", IO.popen([path, "--version"], &:read)
  end

  def test_a_partial_version_takes_its_minor_releases_only
    serve %w[0.5.11 0.6.0 0.6.1 0.6.2-rc.1 0.60.0 0.7.0]

    path = binary("0.6").path

    assert_equal "cabby 0.6.1 (fake)\n", IO.popen([path, "--version"], &:read)
  end

  def test_an_installed_release_of_another_minor_version_is_replaced
    serve %w[0.5.11 0.6.0]
    binary("0.5").path

    path = binary("0.6").path

    assert_equal "cabby 0.6.0 (fake)\n", IO.popen([path, "--version"], &:read)
  end

  def test_a_partial_version_is_satisfied_by_an_installed_patch_release
    serve %w[0.5.8]
    binary("0.5").path
    requests = @releases.requests.size

    binary("0.5").path

    assert_equal requests, @releases.requests.size
  end

  def test_a_download_that_does_not_match_its_checksum_is_refused
    serve %w[0.5.8], checksums: { "cabby-0.5.8-aarch64-apple-darwin.tar.gz" => "0" * 64 }

    error = assert_raises(Cabby::ServerBinary::Error) { binary("0.5.8").path }

    assert_includes error.message, "cabby-0.5.8-aarch64-apple-darwin.tar.gz does not match its checksum"
    assert_empty Dir.glob("#{@dir}/*"), "nothing is installed"
  end

  def test_a_download_that_sha256sums_does_not_list_is_refused
    serve %w[0.5.8], checksums: { "cabby-0.5.8-aarch64-apple-darwin.tar.gz" => nil }

    error = assert_raises(Cabby::ServerBinary::Error) { binary("0.5.8").path }

    assert_includes error.message, "SHA256SUMS does not list cabby-0.5.8-aarch64-apple-darwin.tar.gz"
    assert_empty Dir.glob("#{@dir}/*"), "nothing is installed"
  end

  def test_a_bad_download_keeps_the_installed_binary
    serve %w[0.5.7 0.5.8], checksums: { "cabby-0.5.8-aarch64-apple-darwin.tar.gz" => "0" * 64 }
    binary("0.5.7").path

    assert_raises(Cabby::ServerBinary::Error) { binary("0.5.8").path }

    assert_equal "cabby 0.5.7 (fake)\n", IO.popen([File.join(@dir, "cabby"), "--version"], &:read)
  end

  def test_an_https_download_follows_redirects_to_https
    serve %w[0.5.8]

    path = over_https("0.5.8", redirect_to: "https://objects.test").path

    assert_equal "cabby 0.5.8 (fake)\n", IO.popen([path, "--version"], &:read)
    assert_equal %w[/objects/v0.5.8/cabby-0.5.8-aarch64-apple-darwin.tar.gz /objects/v0.5.8/SHA256SUMS],
                 @releases.requests
  end

  def test_an_https_download_is_never_redirected_to_another_scheme
    serve %w[0.5.8]

    error = assert_raises(Cabby::ServerBinary::Error) { over_https("0.5.8", redirect_to: @releases.url).path }

    assert_match(%r{https://releases\.test/.*redirects to http://127\.0\.0\.1:\d+/objects/.*not https}, error.message)
    assert_empty @releases.requests, "the http address was never requested"
    refute_path_exists File.join(@dir, "cabby")
  end

  def test_a_redirect_without_a_usable_location_is_an_error
    serve %w[0.5.8]
    [nil, ->(_) { "https://[not an address" }].each do |location|
      error = assert_raises(Cabby::ServerBinary::Error) { over_https("0.5.8", location: location).path }

      assert_match(%r{could not download https://releases\.test/.*: a redirect}, error.message)
    end
  end

  def test_redirects_are_followed_a_few_times_only
    serve %w[0.5.8]

    error = assert_raises(Cabby::ServerBinary::Error) { over_https("0.5.8", redirect_to: "https://releases.test").path }

    assert_match(/too many redirects/, error.message)
    assert_empty @releases.requests
  end

  def test_an_unknown_version_says_so
    serve %w[0.5.8]

    assert_match(/no Cabby release 0\.9\.9/, assert_raises(Cabby::ServerBinary::Error) { binary("0.9.9").path }.message)
    assert_match(/no Cabby release 0\.9\b/, assert_raises(Cabby::ServerBinary::Error) { binary("0.9").path }.message)
  end

  def test_the_releases_are_listed_from_the_repository_tags_with_git
    repository = git_repository(%w[v0.5.8 v0.5.10 v0.5.11-rc.1 v0.6.0 latest])

    assert_equal %w[latest v0.5.10 v0.5.11-rc.1 v0.5.8 v0.6.0],
                 Cabby::ServerBinary.git_tags("file://#{repository}").sort
  end

  def test_a_listing_that_fails_says_to_pin_a_full_version
    error = assert_raises(Cabby::ServerBinary::Error) do
      Cabby::ServerBinary.git_tags("file://#{File.dirname(@dir)}/no-such-repository")
    end

    assert_match(/could not list the Cabby releases.*pin a full version such as #{Cabby::Rails::SERVER_VERSION}/m,
                 error.message)
  end

  def test_the_repository_is_read_as_an_address_never_as_an_option
    repository = git_repository(%w[v0.5.8])
    marker = File.join(File.dirname(@dir, 2), "ran")
    system("git", "-C", repository, "remote", "add", "origin", repository, exception: true)

    Dir.chdir(repository) do
      assert_raises(Cabby::ServerBinary::Error) { Cabby::ServerBinary.git_tags("--upload-pack=touch #{marker};") }
    end

    refute_path_exists marker
  end

  def test_without_git_a_partial_version_says_to_pin_a_full_one
    path = ENV.fetch("PATH")
    ENV["PATH"] = File.dirname(@dir)
    error = assert_raises(Cabby::ServerBinary::Error) { Cabby::ServerBinary.git_tags("file:///nowhere") }

    assert_match(/git.*pin a full version/m, error.message)
  ensure
    ENV["PATH"] = path
  end

  def test_a_version_that_is_not_one
    assert_raises(Cabby::ServerBinary::Error) { binary("latest").path }
  end

  def test_the_targets_with_a_prebuilt_server
    {
      %w[x86_64 darwin23] => "x86_64-apple-darwin",
      %w[amd64 darwin24] => "x86_64-apple-darwin",
      %w[arm64 darwin25] => "aarch64-apple-darwin",
      %w[aarch64 darwin23.4.0] => "aarch64-apple-darwin",
      %w[x86_64 linux] => "x86_64-unknown-linux-gnu",
      %w[x86_64 linux-gnu] => "x86_64-unknown-linux-gnu",
      %w[aarch64 linux] => "aarch64-unknown-linux-gnu"
    }.each do |platform, target|
      assert_equal target, Cabby::ServerBinary.new(@dir, "0.10.0", platform: platform).target, platform.inspect
    end
  end

  def test_a_platform_without_a_prebuilt_server_says_how_to_go_on
    [%w[i386 darwin23], %w[x86_64 linux-musl], %w[x64 mingw-ucrt], %w[riscv64 linux]].each do |platform|
      error = assert_raises(Cabby::ServerBinary::Error) { binary("0.5.8", platform: platform).path }

      assert_includes error.message, "no prebuilt Cabby server for #{platform.join("-")}"
      assert_includes error.message, "https://docs.cabbyhq.com/install"
      refute_path_exists @dir
    end
  end

  private

  def serve(versions, **)
    @releases = FakeReleases.new(versions, **)
  end

  def binary(version, platform: APPLE_SILICON)
    list_tags = lambda do |_repository|
      @listings += 1
      @releases.tags
    end
    Cabby::ServerBinary.new(@dir, version, platform: platform, list_tags: list_tags,
                                           releases_url: @releases&.url || "http://127.0.0.1:1")
  end

  # An installer that downloads from https://releases.test, which answers with a redirect to
  # `redirect_to`/objects/<file> (or what `location` gives for the file; none for nil);
  # https://objects.test serves the fake releases' files. Over plain http, as no TLS server
  # runs here.
  def over_https(version, redirect_to: nil, location: ->(file) { "#{redirect_to}/objects/#{file}" })
    releases = @releases.url
    installer = Cabby::ServerBinary.new(@dir, version, platform: APPLE_SILICON, releases_url: "https://releases.test",
                                                       list_tags: ->(_) { @releases.tags })
    installer.define_singleton_method(:get) do |uri|
      case uri.host
      when "releases.test"
        file = uri.path.delete_prefix("/releases/download/")
        Net::HTTPFound.new("1.1", "302", "Found").tap { |response| response["location"] = location&.call(file) }
      when "objects.test" then super(URI("#{releases}#{uri.path}"))
      else super(uri)
      end
    end
    installer
  end

  # A git repository with one commit and these tags, in the test's directory.
  def git_repository(tags)
    repository = File.join(File.dirname(@dir), "releases")
    git = lambda do |*args|
      _, status = Open3.capture2e("git", "-C", repository, "-c", "user.name=Test", "-c", "user.email=test@test",
                                  *args)
      flunk "git #{args.join(" ")} failed" unless status.success?
    end
    FileUtils.mkdir_p(repository)
    git.call("init", "-q")
    git.call("commit", "-q", "--allow-empty", "-m", "releases")
    tags.each { |tag| git.call("tag", tag) }
    repository
  end
end
