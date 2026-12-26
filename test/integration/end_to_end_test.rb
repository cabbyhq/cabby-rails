require "test_helper"
require "securerandom"
require "support/app_server"
require "support/cabby_server"
require "support/ws_client"
require "support/end_to_end"

# The dummy app behind a real cabby binary, driven by real WebSocket clients.
class EndToEndTest < ActiveSupport::TestCase
  include EndToEnd

  setup do
    skip CabbyServer.skip_message unless CabbyServer.bin
    @secret = SecureRandom.hex(16)
    @previous_config = Cabby.config
    Cabby.config = Cabby::Config.new("CABBY_SECRET" => @secret)
    @app = AppServer.new.start
    @clients = []
  end

  teardown do
    @clients&.each(&:close)
    @cabby&.stop
    @app&.stop
    Cabby.config = @previous_config if @previous_config
  end

  test "connect with a cookie, subscribe, receive a broadcast" do
    start_cabby
    client = connect(user_id: 1)

    client.subscribe(CHAT)

    assert_equal({ "identifier" => CHAT, "type" => "confirm_subscription" }, client.receive)

    broadcast("chat_lobby", { text: "hello" })

    assert_equal({ "identifier" => CHAT, "message" => { "text" => "hello" } }, client.receive)
    assert_match(/\[sid=[^\]]+\]/, log_output, "the session id is in the log tags")
  end

  test "a client on the extended protocol gets its session id and has its session restored" do
    start_cabby("--broker=memory")
    cookie = login_cookie(user_id: 1)
    first = WsClient.new(@cabby.ws_url, headers: { "Cookie" => cookie }, protocol: WsClient::EXTENDED_PROTOCOL)
    @clients << first
    welcome = first.receive

    assert_equal "welcome", welcome&.fetch("type"), "no welcome:\n#{@cabby.log_text}"
    assert_predicate welcome["sid"], :present?, "the welcome carries the session id"

    first.subscribe(CHAT)

    assert_equal "confirm_subscription", first.receive&.fetch("type")
    first.close

    second = WsClient.new(@cabby.ws_url("/cable?sid=#{welcome["sid"]}"), headers: { "Cookie" => cookie },
                                                                         protocol: WsClient::EXTENDED_PROTOCOL)
    @clients << second
    restored = second.receive

    assert_equal "welcome", restored&.fetch("type")
    assert restored["restored"], "the session is restored: #{restored.inspect}"
    assert_equal [CHAT], restored["restored_ids"]
  end

  test "perform runs the action: its transmission, and a stream it starts" do
    start_cabby
    client = subscribed_client(user_id: 2)

    client.perform(CHAT, "speak", text: "hi")

    assert_equal({ "identifier" => CHAT, "message" => { "text" => "hi", "room" => "lobby", "user" => "bob" } },
                 client.receive)

    client.perform(CHAT, "follow", room: "other")
    sync(client)
    broadcast("chat_other", { text: "over here" })

    assert_equal({ "identifier" => CHAT, "message" => { "text" => "over here" } }, client.receive)
  end

  test "a client string that looks like a GlobalID stays a string in channel state" do
    start_cabby
    client = subscribed_client(user_id: 1)

    lookups = record_lookups do
      client.perform(CHAT, "remember", room: "gid://dummy/User/2", locale: "gid://dummy/User/2")
      client.perform(CHAT, "state_classes")

      assert_equal({ "room" => "String", "locale" => "String" }, client.receive["message"])
    end

    assert_equal ["gid://dummy/User/1"], lookups.uniq, "only the client's own user is looked up"
  end

  test "a rejected subscription starts no streams" do
    start_cabby
    client = subscribed_client(user_id: 1)
    rejected = { channel: "LateRejectChannel", room: "vault" }.to_json

    client.subscribe(rejected)

    assert_equal({ "identifier" => rejected, "message" => { "note" => "before reject" } }, client.receive)
    assert_equal({ "identifier" => rejected, "type" => "reject_subscription" }, client.receive)

    broadcast("secret_vault", { text: "not for you" })
    broadcast("chat_lobby", { text: "after" })

    assert_equal [{ "identifier" => CHAT, "message" => { "text" => "after" } }], client.drain
  end

  test "an unauthorized connection gets the disconnect message and is closed" do
    start_cabby
    client = open_client

    assert_equal({ "type" => "disconnect", "reason" => "unauthorized", "reconnect" => false }, client.receive)
    assert client.closed?, "the server closes the socket"
  end

  test "a client disconnect runs the app's unsubscribed and disconnect" do
    start_cabby
    client = subscribed_client(user_id: 1)
    client.perform(CHAT, "remember", locale: "fr")
    client.perform(CHAT, "recall")

    assert_equal "fr", client.receive.dig("message", "locale"), "the connection state went through the server"

    client.close

    disconnect = Events.wait_for(:disconnect, timeout: 10)

    refute_nil disconnect, "the app's disconnect ran"
    assert_equal({ user: 1, tenant: nil, locale: "fr" }, disconnect.except(:event))
    unsubscribed = Events.named(:unsubscribed).first

    assert_equal({ channel: "chat", room: "lobby", user: 1, member: nil, settings: nil }, unsubscribed.except(:event))
    assert_operator Events.all.index(unsubscribed), :<, Events.all.index(disconnect)
  end

  test "an explicit http_rpc_secret on both sides" do
    Cabby.config.http_rpc_secret = "explicit-#{@secret}"
    start_cabby("--http_rpc_secret=explicit-#{@secret}")

    connect(user_id: 1)
  end

  test "a wrong RPC secret: the client gets no welcome" do
    Cabby.config = Cabby::Config.new("CABBY_SECRET" => "not-the-servers-secret")
    start_cabby
    client = open_client(cookie: login_cookie(user_id: 1))

    messages = client.drain(window: 1)

    assert(messages.none? { |m| m["type"] == "welcome" }, messages.inspect)
    assert client.closed?, "the server closes a connection it could not authenticate"
  end

  private

  def start_cabby(*flags)
    @cabby = CabbyServer.new("--rpc_host=#{@app.rpc_url}", "--secret=#{@secret}", "--broadcast_adapter=http",
                             *flags).start
  end

  def broadcast(stream, message)
    uri = URI(@cabby.http_url("/_broadcast"))
    request = Net::HTTP::Post.new(uri, "Content-Type" => "application/json",
                                       "Authorization" => "Bearer #{Cabby::Secrets.broadcast_key(@secret)}")
    request.body = { stream: stream, data: message.to_json }.to_json
    response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(request) }

    assert_includes %w[200 201], response.code, response.body
  end
end
