require "test_helper"
require "net/http"
require "tmpdir"
require "support/cabby_server"

# `plugin :cabby` in a real Puma process, for each Puma major version installed here (the
# bundled one, and Puma 6 and 7 when `gem install puma -v "~> 6.0"` and "~> 7.0" put them
# there). The server is a small script that records its pid, arguments and the signals it gets
# in FAKE_CABBY_EVENTS, and its CABBY_* variables in a file next to that.
class PumaPluginTest < ActiveSupport::TestCase
  LIB = File.expand_path("../../lib", __dir__)
  BUNDLED = Gem.loaded_specs.fetch("puma").version
  PUMAS = ["~> 6.0", "~> 7.0", "= #{BUNDLED}"].uniq { |requirement| requirement[/\d+/] }.freeze
  WAIT = 20
  NO_APP_KEYS = "the app's Cabby settings are not loaded in this process".freeze
  GEMFILES = Dir.mktmpdir("cabby-puma-gemfiles")
  Minitest.after_run { FileUtils.rm_rf(GEMFILES) }

  FAKE_SERVER = <<~RUBY.freeze
    #!#{Gem.ruby}
    require "json"
    note = ->(line) { File.open(ENV.fetch("FAKE_CABBY_EVENTS"), "a") { |f| f.puts(line) } }
    File.write("\#{ENV.fetch("FAKE_CABBY_EVENTS")}.env", JSON.generate(ENV.select { |name, _| name.start_with?("CABBY_") }))
    note.call("started \#{Process.pid} \#{ARGV.join(" ")}")
    trap("INT") { note.call("INT") }
    trap("TERM") { note.call("TERM"); exit }
    puts "fake cabby is up"
    $stdout.flush
    sleep
  RUBY

  def setup
    @dir = Dir.mktmpdir("cabby-puma")
    @events = File.join(@dir, "events.log")
    @puma_log = File.join(@dir, "puma.log")
    @pumas = []
    write("config.ru", %(run ->(_) { [200, {}, ["ok"]] }\n))
    FileUtils.mkdir_p(File.join(@dir, "tmp")) # as in a Rails app: tmp_restart needs it
    write("fake-cabby", FAKE_SERVER)
    File.chmod(0o755, File.join(@dir, "fake-cabby"))
  end

  def teardown
    @pumas.each { |pid| kill(pid) }
    server = server_pid_in(File.join(@dir, "tmp/pids/cabby.pid"))
    Process.kill("KILL", -server) if server
    FileUtils.rm_rf(@dir)
  rescue Errno::ESRCH, Errno::EPERM
    FileUtils.rm_rf(@dir)
  end

  PUMAS.each do |requirement|
    major = requirement[/\d+/]

    define_method(:"test_puma_#{major}_starts_the_server_after_boot_and_stops_it_after_puma") do
      puma = start_puma(requirement, %(cabby_command "#{fake} --name=$FAKE_CABBY_NAME 'two words'"))
      server = server_pid

      assert_equal ["started #{server} --name=from-the-shell two words"], events
      assert_equal({ "CABBY_SECRET" => "from-the-env" }, server_env, "Puma's environment, the app not configured")
      assert_includes wait_for_log(/Cabby started/), "Cabby started (pid #{server})"
      assert_includes puma_log, NO_APP_KEYS
      assert_includes puma_log, "fake cabby is up", "the server writes to Puma's output"

      stop(puma)

      assert_equal %w[TERM], events.drop(1)
      refute alive?(server)
      refute_path_exists pidfile
    end

    define_method(:"test_puma_#{major}_ctrl_c_reaches_puma_only_and_puma_then_stops_the_server") do
      puma = start_puma(requirement, %(cabby_command "#{fake} --port=8080"))
      server = server_pid

      Process.kill("INT", -puma) # what a terminal sends to its foreground process group
      Process.wait(puma)

      assert_equal %w[TERM], events.drop(1), "the server got no INT, and TERM once Puma had stopped"
      assert_operator puma_log.index("Gracefully stopping"), :<, puma_log.index("Stopping Cabby"), puma_log
      refute alive?(server)
    end

    define_method(:"test_puma_#{major}_keeps_the_server_running_across_a_restart") do
      puma = start_puma(requirement, %(cabby_command "#{fake} --port=8080"))
      server = server_pid

      Process.kill("USR2", puma)

      wait_for_log(/Cabby is running \(pid #{server}\)/)
      assert alive?(server)
      assert_equal(1, events.count { |line| line.start_with?("started") })

      stop(puma)

      refute alive?(server), "the restarted Puma still stops the server"
    end

    define_method(:"test_puma_#{major}_stops_a_server_left_behind_by_a_killed_puma") do
      config = %(cabby_command "#{fake} --port=8080")
      puma = start_puma(requirement, config)
      left = server_pid
      kill(puma)

      assert alive?(left)

      start_puma(requirement, config)

      wait_for_log(/Stopping a Cabby left running \(pid #{left}\)/)
      refute_equal left, server_pid(other_than: left)
      refute alive?(left)
    end
  end

  # As in a Rails app keeping its keys in the credentials: Puma loaded the app, which has keys
  # its environment does not.
  def test_the_app_keys_reach_the_server_in_its_environment_not_its_command_line
    write("config.ru", <<~RUBY)
      module Cabby
        def self.config = Struct.new(:server_env).new({ "CABBY_SECRET" => "from-the-app", "CABBY_TURBO_STREAMS_SECRET" => "t" })
      end
      run ->(_) { [200, {}, ["ok"]] }
    RUBY
    puma = start_puma(PUMAS.last, %(cabby_command "#{fake} --port=8080"))
    server = server_pid

    assert_equal ["started #{server} --port=8080"], events
    assert_equal({ "CABBY_SECRET" => "from-the-app", "CABBY_TURBO_STREAMS_SECRET" => "t" }, server_env)
    refute_includes wait_for_log(/Cabby started/), NO_APP_KEYS

    stop(puma)
  end

  def test_bin_rails_restart_keeps_the_server_running
    puma = start_puma(PUMAS.last, %(plugin :tmp_restart\ncabby_command "#{fake}"))
    server = server_pid
    FileUtils.touch(File.join(@dir, "tmp/restart.txt")) # what bin/rails restart does

    wait_for_log(/Cabby is running \(pid #{server}\)/)
    stop(puma)

    assert_equal ["started #{server}", "TERM"], events.map(&:strip)
  end

  def test_the_log_and_pidfile_settings
    puma = start_puma(PUMAS.last, <<~RUBY)
      cabby_command "#{fake}"
      cabby_log "log/cabby.log"
      cabby_pidfile "tmp/cabby-server.pid"
    RUBY
    server = server_pid(File.join(@dir, "tmp/cabby-server.pid"))

    log = File.join(@dir, "log/cabby.log")
    wait_until { File.exist?(log) && !File.empty?(log) }
    assert_equal "fake cabby is up\n", File.read(log)
    refute_includes puma_log, "fake cabby is up"

    stop(puma)

    refute alive?(server)
    refute_path_exists File.join(@dir, "tmp/cabby-server.pid")
  end

  def test_a_server_that_exits_is_reported_and_puma_keeps_running
    puma = start_puma(PUMAS.last, %(cabby_command "#{@dir}/missing-cabby --port=8080"))

    wait_for_log(/Cabby exited/)
    wait_until { !File.exist?(pidfile) }
    assert alive?(puma)

    stop(puma)
  end

  def test_the_default_command_is_bin_cabby
    FileUtils.mkdir_p(File.join(@dir, "bin"))
    FileUtils.cp(File.join(@dir, "fake-cabby"), File.join(@dir, "bin/cabby"))
    puma = start_puma(PUMAS.last, "")
    server = server_pid

    stop(puma)

    refute alive?(server)
  end

  def test_with_the_real_server
    skip CabbyServer.skip_message unless CabbyServer.bin

    port = ChildProcess.free_port
    flags = "--port=#{port} --host=127.0.0.1 --norpc --broadcast_adapter=http --presets=none --ignore-config-path"
    puma = start_puma(PUMAS.last, %(cabby_command "#{CabbyServer.bin} #{flags}"))
    wait_until { health(port) == "200" }
    server = server_pid_in(pidfile)

    stop(puma)

    refute alive?(server)
    assert_nil health(port), "the server's port is closed"
    assert_includes puma_log, "Starting Cabby #{CabbyServer.version}"
  end

  private

  def fake = File.join(@dir, "fake-cabby")

  def pidfile = File.join(@dir, "tmp/pids/cabby.pid")

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(File.join(@dir, path)))
    File.write(File.join(@dir, path), content)
  end

  # Puma under its own bundle (Gemfile with only Puma), in its own process group as a terminal
  # would run it; returns its pid once it has booted.
  def start_puma(requirement, settings)
    gemfile = puma_gemfile(requirement)
    write("puma.rb", <<~RUBY)
      $LOAD_PATH.unshift #{LIB.inspect}
      bind "tcp://127.0.0.1:0"
      threads 1, 1
      plugin :cabby
      #{settings}
    RUBY
    boots = puma_log.scan("Use Ctrl-C to stop").size
    pid = Bundler.with_unbundled_env do
      Process.spawn({ "BUNDLE_GEMFILE" => gemfile, "CABBY_SECRET" => "from-the-env", "FAKE_CABBY_EVENTS" => @events,
                      "FAKE_CABBY_NAME" => "from-the-shell" },
                    "bundle", "exec", "puma", "-C", "puma.rb", "config.ru",
                    chdir: @dir, pgroup: true, out: [@puma_log, "a"], err: %i[child out])
    end
    @pumas << pid
    wait_until do
      flunk "Puma exited:\n#{puma_log}" if Process.waitpid(pid, Process::WNOHANG)
      puma_log.scan("Use Ctrl-C to stop").size > boots
    end
    pid
  end

  # A Gemfile with only Puma, locked to the installed gems once per run.
  def puma_gemfile(requirement)
    gemfile = File.join(GEMFILES, requirement.delete("~>= "), "Gemfile")
    unless File.exist?(gemfile)
      FileUtils.mkdir_p(File.dirname(gemfile))
      File.write(gemfile, %(source "https://rubygems.org"\ngem "puma", "#{requirement}"\n))
      Bundler.with_unbundled_env do
        system({ "BUNDLE_GEMFILE" => gemfile }, "bundle", "lock", "--local", out: File::NULL, err: File::NULL)
      end
    end
    unless File.exist?("#{gemfile}.lock")
      skip "no Puma #{requirement} installed: gem install puma -v \"#{requirement}\""
    end
    gemfile
  end

  def stop(puma)
    Process.kill("TERM", puma)
    Process.wait(puma)
    @pumas.delete(puma)
  end

  def kill(pid)
    Process.kill("KILL", -pid)
    Process.wait(pid)
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  ensure
    @pumas.delete(pid)
  end

  # The pid in the pidfile, once that server has started.
  def server_pid(path = pidfile, other_than: nil)
    wait_until do
      (pid = server_pid_in(path)) && pid != other_than && events.any? { |line| line.start_with?("started #{pid}") }
    end
    server_pid_in(path)
  end

  def server_pid_in(path)
    pid = File.read(path).to_i if File.exist?(path)
    pid if pid&.positive?
  end

  # The keys the server got in its environment.
  def server_env = JSON.parse(File.read("#{@events}.env")).slice("CABBY_SECRET", "CABBY_TURBO_STREAMS_SECRET")

  def events = File.exist?(@events) ? File.readlines(@events, chomp: true) : []

  def puma_log = File.exist?(@puma_log) ? File.read(@puma_log) : ""

  def wait_for_log(pattern)
    wait_until { puma_log.match?(pattern) }
    puma_log
  end

  def wait_until(what = "Puma and the server", &)
    super(what, timeout: WAIT, details: -> { "Puma's log:\n#{puma_log}\nevents:\n#{events.join("\n")}" }, &)
  end

  def alive?(pid)
    Process.kill(0, pid)
    # A child that exited is alive until reaped.
    Process.waitpid(pid, Process::WNOHANG).nil?
  rescue Errno::ECHILD
    true
  rescue Errno::ESRCH
    false
  end

  def health(port)
    Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/health")).code
  rescue SystemCallError, IOError
    nil
  end
end
