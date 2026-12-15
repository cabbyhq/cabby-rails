require "test_helper"
require "support/recording_broadcaster"

class BroadcastTest < ActiveSupport::TestCase
  setup do
    @previous = Cabby.config
    Cabby.config = Cabby::Config.new({})
    @recorder = RecordingBroadcaster.new
    Cabby.broadcaster = @recorder
  end

  teardown { Cabby.config = @previous }

  test "a hash is encoded once into the data string" do
    Cabby.broadcast("chat", { text: "hi", at: 1 })

    assert_equal ['{"stream":"chat","data":"{\"text\":\"hi\",\"at\":1}"}'], @recorder.sent
  end

  test "an array is encoded once, a string is sent as it is" do
    Cabby.broadcast("chat", [1, "two"])
    Cabby.broadcast("chat", '{"already":"json"}')
    Cabby.broadcast("chat", "plain text")

    assert_equal ["[1,\"two\"]", '{"already":"json"}', "plain text"], @recorder.payloads.pluck("data")
  end

  test "values are encoded the way Action Cable encodes them" do
    Cabby.broadcast("chat", { user: User.find(1), at: Time.utc(2026, 1, 2) })

    assert_equal({ "user" => { "id" => 1 }, "at" => "2026-01-02T00:00:00.000Z" },
                 JSON.parse(@recorder.payloads.first["data"]))
  end

  test "exclude_socket and transient go into meta" do
    Cabby.broadcast("chat", "x", exclude_socket: "sid-1")
    Cabby.broadcast("chat", "x", transient: true)
    Cabby.broadcast("chat", "x", exclude_socket: nil, transient: false)

    assert_equal [{ "exclude_socket" => "sid-1" }, { "transient" => true }, nil], @recorder.payloads.pluck("meta")
  end

  test "single and batched exclusions keep only the session id" do
    Cabby.broadcast("chat", "x", exclude_socket: "sid-1--restore-token")
    Cabby.broadcast_batch([{ stream: "chat", data: "y", exclude_socket: "sid-2--restore-token" }])

    single, batch = @recorder.payloads
    assert_equal({ "exclude_socket" => "sid-1" }, single["meta"])
    assert_equal({ "exclude_socket" => "sid-2" }, batch.first["meta"])
  end

  test "an unknown option is refused" do
    assert_raises(ArgumentError) { Cabby.broadcast("chat", "x", to_everyone: true) }
    assert_empty @recorder.sent
  end

  test "a batch is one array" do
    Cabby.broadcast_batch([{ stream: "a", data: { n: 1 } }, { stream: "b", data: "two", exclude_socket: "sid-2" }])
    Cabby.broadcast_batch([])

    assert_equal ['[{"stream":"a","data":"{\"n\":1}"},{"stream":"b","data":"two","meta":{"exclude_socket":"sid-2"}}]'],
                 @recorder.sent
  end

  test "the disconnect command" do
    Cabby.disconnect('{"current_user":{"_cabby_gid":"gid://dummy/User/1"}}', reconnect: false)

    assert_equal [{ "command" => "disconnect",
                    "payload" => { "identifier" => '{"current_user":{"_cabby_gid":"gid://dummy/User/1"}}',
                                   "reconnect" => false } }], @recorder.payloads
  end

  test "the disconnect command goes to the broadcaster's remote_disconnect when it has one" do
    disconnects = []
    @recorder.define_singleton_method(:remote_disconnect) { |json| disconnects << json }
    # A broadcaster's own disconnect (closing its connection, say) is not the command's.
    @recorder.define_singleton_method(:disconnect) { flunk "called the broadcaster's disconnect" }

    Cabby.disconnect("{}", reconnect: true)

    assert_empty @recorder.sent
    assert_equal([{ "command" => "disconnect", "payload" => { "identifier" => "{}", "reconnect" => true } }],
                 disconnects.map { |json| JSON.parse(json) })
  end

  test "the broadcaster follows the configured adapter" do
    Cabby.config = Cabby::Config.new("CABBY_SECRET" => "s3cret")

    broadcaster = Cabby.broadcaster

    assert_kind_of Cabby::Broadcast::HTTP, broadcaster
    assert_same broadcaster, Cabby.broadcaster
    assert_equal "http://localhost:8080/_broadcast", broadcaster.url.to_s
  end

  test "a new config builds a new broadcaster" do
    first = (Cabby.config = Cabby::Config.new({})) && Cabby.broadcaster
    Cabby.config = Cabby::Config.new({})

    refute_same first, Cabby.broadcaster
  end

  test "an unknown adapter is a configuration error that names the known ones" do
    Cabby.config = Cabby::Config.new("CABBY_BROADCAST_ADAPTER" => "carrier-pigeon")

    error = assert_raises(Cabby::ConfigurationError) { Cabby.broadcaster }
    assert_match(/carrier-pigeon/, error.message)
    assert_match(/http, postgres, redisx, redis, nats/, error.message)
  end
end
