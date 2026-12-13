require "socket"

# A tiny HTTP/1.1 server for broadcaster tests: keeps connections alive, records every request
# with the connection it came on, and answers from a script.
class StubHttp
  Request = Struct.new(:verb, :path, :headers, :body, :connection)

  attr_reader :port

  # Each step of the script is [status, body] or [status, body, headers], :drop (read the request, close without an
  # answer) or :hang (read the request, never answer). Once the script is used up: 201.
  def initialize(script = [])
    @script = Queue.new
    script.each { |step| @script << step }
    @requests = Queue.new
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @connections = 0
    @threads = []
    @acceptor = Thread.new { accept_loop }
  end

  def url(path = "/_broadcast") = "http://127.0.0.1:#{port}#{path}"

  def requests
    list = []
    list << @requests.pop until @requests.empty?
    list
  end

  def stop
    @server.close
    @acceptor.join(1)
    @threads.each(&:kill)
  end

  private

  def accept_loop
    loop do
      socket = @server.accept
      @connections += 1
      id = @connections
      @threads << Thread.new { serve(socket, id) }
    end
  rescue IOError, SystemCallError
    nil
  end

  def serve(socket, id)
    while (request = read_request(socket, id))
      @requests << request
      step = @script.empty? ? [201, ""] : @script.pop
      case step
      when :drop then return socket.close
      when :hang then return sleep
      else answer(socket, *step)
      end
    end
  rescue IOError, SystemCallError
    nil
  ensure
    socket.close unless socket.closed?
  end

  def read_request(socket, id)
    line = socket.gets or return
    headers = {}
    while (header = socket.gets) && header != "\r\n"
      name, value = header.split(":", 2)
      headers[name.downcase] = value.strip
    end
    body = socket.read(headers.fetch("content-length", "0").to_i)
    verb, path = line.split
    Request.new(verb, path, headers, body, id)
  end

  def answer(socket, status, body, headers = {})
    extra = headers.map { |name, value| "#{name}: #{value}\r\n" }.join
    socket.write("HTTP/1.1 #{status} Whatever\r\nContent-Type: text/plain\r\n#{extra}" \
                 "Content-Length: #{body.bytesize}\r\n\r\n#{body}")
  end
end
