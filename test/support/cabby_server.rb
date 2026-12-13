require "net/http"
require "support/child_process"

# A real cabby binary on free ports.
class CabbyServer < ChildProcess
  class << self
    def bin = executable("CABBY_BIN", "cabby")

    def skip_message = missing("CABBY_BIN", "cabby")

    # The server's version, as `cabby --version` prints it first.
    def version = @version ||= IO.popen([bin, "--version"], &:read)[/\Acabby (\S+)/, 1]
  end

  attr_reader :broadcast_port

  # `separate_broadcast_port: true` serves broadcasts on a port of their own; `env` holds
  # CABBY_* variables the server gets in its environment.
  def initialize(*args, env: {}, separate_broadcast_port: false)
    super()
    @args = args
    @env = env
    @separate_broadcast_port = separate_broadcast_port
  end

  def ws_url(path = "/cable") = "ws://127.0.0.1:#{port}#{path}"

  def http_url(path) = "http://127.0.0.1:#{port}#{path}"

  def broadcast_url = "http://127.0.0.1:#{broadcast_port || port}/_broadcast"

  private

  def command
    @broadcast_port = ChildProcess.free_port if @separate_broadcast_port
    extra = @broadcast_port ? ["--http_broadcast_port=#{@broadcast_port}"] : []
    [self.class.bin, "--port=#{port}", "--host=127.0.0.1", "--ignore-config-path", "--presets=none", *extra, *@args]
  end

  def ready?
    Net::HTTP.get_response(URI(http_url("/health"))).code == "200"
  rescue SystemCallError, IOError, Net::ReadTimeout
    false
  end
end
