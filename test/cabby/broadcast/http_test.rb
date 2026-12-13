require "test_helper"
require "support/stub_http"

class HttpBroadcastTest < Minitest::Test
  JSON_BODY = '{"stream":"chat","data":"hi"}'.freeze
  DISCONNECT = '{"command":"disconnect","payload":{"identifier":"{}","reconnect":true}}'.freeze

  def teardown
    @broadcaster&.shutdown
    @stub&.stop
  end

  def test_posts_the_json_with_the_bearer
    broadcaster(key: "s3cret").broadcast(JSON_BODY)

    request = @stub.requests.sole

    assert_equal "POST", request.verb
    assert_equal "/_broadcast", request.path
    assert_equal "application/json", request.headers["content-type"]
    assert_equal "Bearer s3cret", request.headers["authorization"]
    assert_equal JSON_BODY, request.body
  end

  def test_no_authorization_header_without_a_key
    broadcaster(key: nil).broadcast(JSON_BODY)

    refute @stub.requests.sole.headers.key?("authorization")
  end

  def test_the_connection_is_kept_alive
    broadcaster.broadcast(JSON_BODY)
    @broadcaster.broadcast(JSON_BODY)

    assert_equal [1, 1], @stub.requests.map(&:connection)
  end

  def test_one_retry_on_a_stale_connection
    broadcaster([[201, ""], :drop]).broadcast(JSON_BODY)
    @broadcaster.broadcast(JSON_BODY)

    requests = @stub.requests

    assert_equal 3, requests.size
    assert_equal [1, 1, 2], requests.map(&:connection)
    assert_equal [JSON_BODY] * 3, requests.map(&:body)
  end

  def test_a_connection_dropped_twice_is_an_error
    error = assert_raises(Cabby::BroadcastError) { broadcaster(%i[drop drop]).broadcast(JSON_BODY) }

    assert_match(/connection/i, error.message)
    assert_equal 2, @stub.requests.size
  end

  def test_a_refusal_is_an_error_with_the_status_and_an_excerpt_that_never_shows_the_key
    error = assert_raises(Cabby::BroadcastError) do
      broadcaster([[401, "Unauthorized"]], key: "very-secret-key").broadcast(JSON_BODY)
    end

    assert_equal 401, error.status
    assert_match(/401.*Unauthorized/, error.message)
    refute_includes error.message, "very-secret-key"
  end

  def test_a_server_error_has_a_short_excerpt
    error = assert_raises(Cabby::BroadcastError) { broadcaster([[500, "x" * 5000]]).broadcast(JSON_BODY) }

    assert_equal 500, error.status
    assert_operator error.message.size, :<, 400
    assert_equal 1, @stub.requests.size, "not sent again"
  end

  def test_a_broadcast_answered_503_is_not_sent_again
    error = assert_raises(Cabby::BroadcastError) { broadcaster([[503, "unavailable"]]).broadcast(JSON_BODY) }

    assert_equal 503, error.status
    assert_equal 1, @stub.requests.size
    assert_empty @waits
  end

  # Cabby answers 503 to a disconnect command it delivered but could not keep across restarts:
  # sending it again is safe.
  def test_a_disconnect_answered_503_is_sent_once_more_after_a_short_wait
    broadcaster([[503, "not kept"]]).remote_disconnect(DISCONNECT)

    assert_equal [DISCONNECT] * 2, @stub.requests.map(&:body)
    assert_equal [Cabby::Broadcast::HTTP::RETRY_WAIT], @waits
  end

  def test_a_disconnect_answered_503_twice_is_an_error
    error = assert_raises(Cabby::BroadcastError) do
      broadcaster([[503, "not kept"], [503, "not kept"]]).remote_disconnect(DISCONNECT)
    end

    assert_equal 503, error.status
    assert_match(/503.*not kept/, error.message)
    assert_equal 2, @stub.requests.size
    assert_equal 1, @waits.size
  end

  def test_the_wait_before_sending_a_disconnect_again_follows_retry_after_up_to_a_bound
    waits = { "1" => 1.0, "0" => 0.0, "3600" => Cabby::Broadcast::HTTP::MAX_RETRY_WAIT,
              "Wed, 21 Oct 2026 07:28:00 GMT" => Cabby::Broadcast::HTTP::RETRY_WAIT }
    broadcaster(waits.keys.flat_map { |retry_after| [[503, "", { "Retry-After" => retry_after }], [201, ""]] })

    waits.size.times { @broadcaster.remote_disconnect(DISCONNECT) }

    assert_equal waits.values, @waits
    assert_equal 1.0, Cabby::Broadcast::HTTP::MAX_RETRY_WAIT
  end

  def test_a_read_timeout_is_an_error_and_not_retried
    error = assert_raises(Cabby::BroadcastError) { broadcaster([:hang], read_timeout: 0.3).broadcast(JSON_BODY) }

    assert_match(/timed out|timeout/i, error.message)
    assert_equal 1, @stub.requests.size
  end

  def test_a_server_that_is_not_there_is_an_error
    port = TCPServer.new("127.0.0.1", 0).then { |s| s.addr[1].tap { s.close } }
    @broadcaster = Cabby::Broadcast::HTTP.new(url: "http://127.0.0.1:#{port}/_broadcast", key: nil,
                                              open_timeout: 1, read_timeout: 1)

    assert_raises(Cabby::BroadcastError) { @broadcaster.broadcast(JSON_BODY) }
  end

  def test_concurrent_broadcasts
    broadcaster
    8.times.map { Thread.new { 5.times { @broadcaster.broadcast(JSON_BODY) } } }.each(&:join)

    assert_equal 40, @stub.requests.size
  end

  private

  # The broadcaster's waits are recorded rather than slept.
  def broadcaster(script = [], key: nil, read_timeout: 2)
    @stub = StubHttp.new(script)
    @broadcaster = Cabby::Broadcast::HTTP.new(url: @stub.url, key: key, open_timeout: 1, read_timeout: read_timeout)
    waits = @waits = []
    @broadcaster.define_singleton_method(:sleep) { |seconds| waits << seconds }
    @broadcaster
  end
end
