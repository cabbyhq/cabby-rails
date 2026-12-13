require "fileutils"
require "shellwords"

module Cabby
  # The server process `plugin :cabby` runs (lib/puma/plugin/cabby.rb): started through the
  # shell in a process group of its own, its pid kept in a file so a restarted Puma finds it
  # again. The standard library alone: only Puma loads it.
  class PumaServer
    def initialize(command:, log:, pidfile:, log_writer:)
      @command = command
      @log = log
      @pidfile = File.expand_path(pidfile)
      @log_writer = log_writer
    end

    def start
      @pid = running_server || spawn_server
      return unless @pid

      @waiter = Process.detach(@pid)
      # Puma no longer runs in_background blocks once it has booted.
      Thread.new { watch(@pid, @waiter) }
    end

    def stop
      return unless @pid

      @stopping = true
      log "* Stopping Cabby (pid #{@pid})"
      stop_group(@pid, @waiter)
      remove_pidfile(@pid)
    end

    private

    def spawn_server
      output = @log ? { out: [@log, "a"], err: %i[child out] } : {}
      FileUtils.mkdir_p(File.dirname(@log)) if @log
      # exec: the shell becomes the server, so the pid is the server's.
      pid = Process.spawn(app_keys, "/bin/sh", "-c", "exec #{@command}", pgroup: true, **output)
      FileUtils.mkdir_p(File.dirname(@pidfile))
      File.write(@pidfile, pid.to_s)
      log "* Cabby started (pid #{pid}): #{@command}"
      pid
    rescue SystemCallError => e
      log "! Cabby did not start (#{@command}): #{e.message}"
      nil
    end

    # The app's keys, as the variables the server reads, when this Puma has loaded the app (as
    # in development, where Puma runs the app in its own process): a key kept in the
    # credentials reaches the server in its environment. In cluster mode without preload_app!
    # the app loads in the workers only, and the server gets Puma's environment as it is.
    def app_keys
      return Cabby.config.server_env if Cabby.respond_to?(:config)

      log "* Cabby: the app's Cabby settings are not loaded in this process (as in Puma's cluster " \
          "mode without preload_app!): the server gets the keys in Puma's environment only"
      {}
    end

    # The server this Puma started before it restarted (Puma restarts by replacing its process,
    # which keeps its children). A server another Puma left running is stopped.
    def running_server
      pid = File.read(@pidfile).to_i if File.exist?(@pidfile)
      return unless pid&.positive? && server?(pid)
      return unless Process.waitpid(pid, Process::WNOHANG).nil?

      log "* Cabby is running (pid #{pid})"
      pid
    rescue Errno::ECHILD
      log "* Stopping a Cabby left running (pid #{pid})"
      stop_group(pid)
      nil
    end

    # Whether `pid` leads its own process group and runs the configured command, rather than
    # being a process that got the pid of an earlier server.
    def server?(pid)
      program = File.basename(Shellwords.split(@command).first.to_s)
      Process.getpgid(pid) == pid && IO.popen(["ps", "-o", "command=", "-p", pid.to_s], &:read).include?(program)
    rescue SystemCallError
      false
    end

    def watch(pid, waiter)
      status = waiter.value
      return if @stopping

      remove_pidfile(pid)
      log "! Cabby exited (#{status})"
    end

    # TERM to the server's process group, then KILL if it is still there after 10 seconds.
    def stop_group(pid, waiter = nil)
      Process.kill("TERM", -pid)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
      until waiter ? waiter.join(0.05) : !group_alive?(pid)
        return Process.kill("KILL", -pid) if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.05 unless waiter
      end
    rescue Errno::ESRCH
      nil
    end

    def group_alive?(pid)
      Process.kill(0, -pid)
      true
    rescue Errno::ESRCH
      false
    end

    def remove_pidfile(pid)
      File.delete(@pidfile) if File.exist?(@pidfile) && File.read(@pidfile).to_i == pid
    rescue SystemCallError
      nil
    end

    def log(message)
      @log_writer.log(message)
    rescue IOError, SystemCallError
      nil
    end
  end
end
