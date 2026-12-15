require "test_helper"
require "support/recording_broadcaster"

# The X-Socket-ID header of an HTTP request (the browser client's sessionId) is the current
# session id while the app handles that request, and only then.
class SocketIdTest < ActionDispatch::IntegrationTest
  setup do
    @previous = Cabby.config
    Cabby.config = Cabby::Config.new({})
    @recorder = RecordingBroadcaster.new
    Cabby.broadcaster = @recorder
  end

  teardown { Cabby.config = @previous }

  test "a controller's broadcast with to_others: true skips the socket that sent the request" do
    post "/messages", params: { room: "lobby", text: "hi" }, headers: { "X-Socket-ID" => "sid-7" }

    assert_equal({ "sid" => "sid-7" }, response.parsed_body)
    assert_equal [{ "stream" => "chat_lobby", "data" => '{"text":"hi"}', "meta" => { "exclude_socket" => "sid-7" } }],
                 @recorder.payloads
  end

  test "a signed header gives the app and the broadcast only the session id" do
    post "/messages", params: { room: "lobby", text: "hi" }, headers: { "X-Socket-ID" => "sid-7--restore--token" }

    assert_equal({ "sid" => "sid-7" }, response.parsed_body)
    assert_equal "sid-7", request.headers["X-Socket-ID"]
    assert_equal [{ "exclude_socket" => "sid-7" }], @recorder.payloads.pluck("meta")
    refute_includes log_output, "restore--token"
    assert_nil Cabby::Rails.current_sid
  end

  test "a restore token without an id gives no exclusion" do
    post "/messages", params: { room: "lobby", text: "hi" }, headers: { "X-Socket-ID" => "--token" }

    assert_nil response.parsed_body["sid"]
    assert_equal [nil], @recorder.payloads.pluck("meta")
  end

  test "the session id does not outlive its request" do
    post "/messages", params: { room: "lobby", text: "first" }, headers: { "X-Socket-ID" => "sid-7" }

    assert_nil Cabby::Rails.current_sid

    post "/messages", params: { room: "lobby", text: "second" }

    assert_equal({ "sid" => nil }, response.parsed_body)
    assert_equal [{ "exclude_socket" => "sid-7" }, nil], @recorder.payloads.pluck("meta")
  end

  test "a blank header is no session id" do
    post "/messages", params: { room: "lobby", text: "hi" }, headers: { "X-Socket-ID" => "" }

    assert_equal({ "sid" => nil }, response.parsed_body)
  end

  test "an RPC call keeps the session id the server sent" do
    answer = rpc(:command, { "command" => "message", "identifier" => identifier("ChatChannel", room: "lobby"),
                             "connection_identifiers" => "{}", "data" => { action: "whoami" }.to_json,
                             "env" => cable_env(istate: { "room" => '"lobby"' }) },
                 "X-Anycable-Meta-Sid" => "sid-42", "X-Socket-ID" => "sid-from-a-header")

    assert_equal "sid-42", transmissions(answer).first.dig("message", "sid")
  end

  test "the middleware is in the app's stack" do
    assert_includes Rails.application.middleware.map(&:klass), Cabby::Rails::SocketId
  end
end
