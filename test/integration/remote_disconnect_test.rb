require "test_helper"
require "securerandom"
require "support/end_to_end"
require "support/rpc_calls"

class RemoteDisconnectTest < ActiveSupport::TestCase
  include EndToEnd

  setup do
    skip CabbyServer.skip_message unless CabbyServer.bin
    @previous_config = Cabby.config
    @app = AppServer.new.start
    @clients = []
    @calls = RpcCalls.new
    secret = SecureRandom.hex(16)
    @cabby = CabbyServer.new("--rpc_host=#{@app.rpc_url}", "--secret=#{secret}", "--broadcast_adapter=http").start
    Cabby.config = Cabby::Config.new("CABBY_SECRET" => secret, "CABBY_BROADCAST_URL" => @cabby.broadcast_url)
  end

  teardown do
    @clients&.each(&:close)
    @cabby&.stop
    @app&.stop
    @calls&.stop
    Cabby.config = @previous_config if @previous_config
  end

  test "remote_connections.where(...).disconnect closes that user's client only" do
    alice = subscribed_client(user_id: 1)
    bob = subscribed_client(user_id: 2)

    ActionCable.server.remote_connections.where(current_user: User.find(1), tenant: nil,
                                                visit: nil).disconnect(reconnect: false)

    message = alice.receive

    assert_equal "disconnect", message["type"]
    assert_equal false, message["reconnect"]
    assert alice.closed?, "alice's socket closes"
    sync(bob)
    refute bob.closed?(timeout: 0.2)
  end

  test "a client identified by a Global ID string is disconnected by that string, with no lookup" do
    assert_no_lookups do
      one, two = global_id_strings.map { |string| tenant_client(string) }

      ActionCable.server.remote_connections.where(current_user: nil, tenant: global_id_strings.first, visit: nil)
                 .disconnect(reconnect: false)

      assert_equal "disconnect", one.receive&.fetch("type")
      assert one.closed?, "its socket closes"
      two.perform(CHAT, "identity")

      assert_equal({ "tenant" => global_id_strings.last, "tenant_class" => "String" }, two.receive&.fetch("message"))
      # The app hears of it after the client does.
      wait_until("the disconnect call to finish", details: -> { @cabby.log_text }) { @calls.count("disconnect") == 1 }

      assert_equal global_id_strings.first, Events.named(:disconnect).sole[:tenant]
    end
  end

  test "reconnect defaults to true" do
    alice = subscribed_client(user_id: 1)

    ActionCable.server.remote_connections.where(current_user: User.find(1), tenant: nil, visit: nil).disconnect

    message = alice.receive

    assert_equal "disconnect", message["type"]
    assert_equal true, message["reconnect"]
  end

  private

  # A client in the lobby whose token names only the tenant.
  def tenant_client(tenant)
    client = WsClient.new("#{@cabby.ws_url}?jid=#{Cabby.jwt(tenant: tenant)}")
    @clients << client

    assert_equal "welcome", client.receive&.fetch("type"), @cabby.log_text
    client.subscribe(CHAT)

    assert_equal "confirm_subscription", client.receive&.fetch("type")
    client
  end
end
