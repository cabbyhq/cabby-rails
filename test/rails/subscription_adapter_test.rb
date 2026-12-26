require "test_helper"
require "support/recording_broadcaster"

# `adapter: cabby` in config/cable.yml: Action Cable's broadcasts and remote disconnects go to
# the server.
class SubscriptionAdapterTest < ActionDispatch::IntegrationTest
  setup do
    @previous = Cabby.config
    Cabby.config = Cabby::Config.new({})
    @recorder = RecordingBroadcaster.new
    Cabby.broadcaster = @recorder
  end

  teardown { Cabby.config = @previous }

  test "the app's pubsub is the Cabby adapter" do
    pubsub = ActionCable.server.pubsub

    assert_instance_of ActionCable::SubscriptionAdapter::Cabby, pubsub
  end

  test "with adapter: cabby the app's server has the gem's remote connections from boot" do
    assert_instance_of Cabby::Rails::RemoteConnections, ActionCable.server.remote_connections
  end

  test "ActionCable.server.broadcast reaches the server" do
    ActionCable.server.broadcast("chat_lobby", { text: "hi" })

    assert_equal [{ "stream" => "chat_lobby", "data" => '{"text":"hi"}' }], @recorder.payloads
  end

  test "a channel's broadcast_to reaches the server" do
    user = User.find(1)
    UserChannel.broadcast_to(user, { note: "for alice" })

    assert_equal [{ "stream" => UserChannel.broadcasting_for(user), "data" => '{"note":"for alice"}' }],
                 @recorder.payloads
  end

  test "subscribe confirms at once and holds nothing; unsubscribe and shutdown are no-ops" do
    adapter = ActionCable.server.pubsub
    confirmed = false

    adapter.subscribe("chat_lobby", ->(_) {}, -> { confirmed = true })
    adapter.unsubscribe("chat_lobby", ->(_) {})
    adapter.shutdown

    assert confirmed
    assert_empty @recorder.sent
  end

  test "remote_connections.where(...).disconnect sends the identifiers string /connect answered" do
    connected = connect!(cookie: login_cookies(user_id: 1))

    ActionCable.server.remote_connections.where(current_user: User.find(1), tenant: nil, visit: nil).disconnect
    ActionCable.server.remote_connections.where(current_user: User.find(1), tenant: nil, visit: nil)
               .disconnect(reconnect: false)

    assert_equal [
      { "command" => "disconnect", "payload" => { "identifier" => connected["identifiers"], "reconnect" => true } },
      { "command" => "disconnect", "payload" => { "identifier" => connected["identifiers"], "reconnect" => false } }
    ], @recorder.payloads
  end

  test "every identifier counts, in any order" do
    connected = connect!(cookie: login_cookies(user_id: 2), headers: { "x-tenant" => "acme" }, query: "visit=3")

    ActionCable.server.disconnect(visit: 3, tenant: "acme", current_user: User.find(2))

    assert_equal connected["identifiers"], @recorder.payloads.sole.dig("payload", "identifier")
  end

  test "a remote disconnect by a Global ID string or symbol sends the string /connect answered, with no lookup" do
    assert_no_lookups do
      global_id_strings.each do |string|
        answered = connect!(query: "anonymous=1", headers: { "x-tenant" => string })["identifiers"]

        [string, string.to_sym].each do |tenant|
          @recorder.sent.clear
          ActionCable.server.remote_connections.where(current_user: nil, tenant: tenant, visit: nil).disconnect

          assert_equal [{ "command" => "disconnect", "payload" => { "identifier" => answered, "reconnect" => true } }],
                       @recorder.payloads
        end
      end
    end
  end

  test "every declared identifier is required, as in Action Cable" do
    assert_raises(ActionCable::RemoteConnections::RemoteConnection::InvalidIdentifiersError) do
      ActionCable.server.remote_connections.where(current_user: User.find(1))
    end
    assert_empty @recorder.sent
  end

  test "an identifier the connection does not declare is refused" do
    assert_raises(ActionCable::RemoteConnections::RemoteConnection::InvalidIdentifiersError) do
      ActionCable.server.remote_connections.where(curent_user: User.find(1), tenant: nil, visit: nil)
    end
    assert_empty @recorder.sent
  end
end
