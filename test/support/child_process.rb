require "socket"
require "tempfile"

# A server started as a child process on a free port for one test, stopped in every exit path
# (teardown, the end of the run, or the process exiting).
class ChildProcess
  BOOT_TIMEOUT = 15

  class << self
    # The program a test starts: the path in the variable `env`, or `command` on the PATH.
    def executable(env, command)
      path = ENV[env].to_s
      return (path if File.executable?(path)) unless path.empty?

      ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).map { |dir| File.join(dir, command) }.find { |file| File.executable?(file) }
    end

    def missing(env, command)
      "no #{command}: put it on the PATH or set #{env}#{" (#{ENV[env]} is not executable)" if ENV[env]}"
    end

    def free_port
      server = TCPServer.new("127.0.0.1", 0)
      server.addr[1]
    ensure
      server&.close
    end

    def running
      @running ||= []
    end

    def stop_all = running.dup.each(&:stop)
  end

  attr_reader :port

  # `env`: variables the process gets besides PATH, HOME and TMPDIR.
  def initialize(env: {})
    @env = env
  end

  def start
    3.times do
      @port = ChildProcess.free_port
      @log = Tempfile.new([name, ".log"])
      # Servers read settings from their environment: nothing from the developer's shell leaks in.
      @pid = Process.spawn(ENV.slice("PATH", "HOME", "TMPDIR").merge(env), *command,
                           out: @log.path, err: @log.path, pgroup: true, unsetenv_others: true)
      ChildProcess.running << self
      return self if ready_in_time?

      stop
    end
    raise "#{name} did not start:\n#{log_text}"
  end

  def stop
    return unless @pid

    pid = @pid
    @pid = nil
    ChildProcess.running.delete(self)
    terminate(pid)
  end

  def log_text
    @log && File.exist?(@log.path) ? File.read(@log.path) : ""
  end

  private

  attr_reader :env

  def name = self.class.name.downcase

  def ready_in_time?
    deadline = monotonic + BOOT_TIMEOUT
    while monotonic < deadline
      return false if exited?
      return true if ready?

      sleep 0.05
    end
    false
  end

  def port_open?
    TCPSocket.new("127.0.0.1", port).close
    true
  rescue SystemCallError
    false
  end

  def exited?
    Process.waitpid(@pid, Process::WNOHANG)
  rescue Errno::ECHILD
    true
  end

  def terminate(pid)
    Process.kill("TERM", -pid)
    deadline = monotonic + 5
    until Process.waitpid(pid, Process::WNOHANG)
      if monotonic > deadline
        Process.kill("KILL", -pid)
        Process.waitpid(pid)
        break
      end
      sleep 0.02
    end
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  end

  def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end

Minitest.after_run { ChildProcess.stop_all }
at_exit { ChildProcess.stop_all }
