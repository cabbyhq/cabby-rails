require "test_helper"

# /connect runs the app's own ApplicationCable::Connection#connect.
class ConnectTest < ActionDispatch::IntegrationTest
  WELCOME = { "type" => "welcome" }.freeze

  test "a signed cookie identifies the user; the answer is success with the welcome message" do
    answer = connect!(cookie: login_cookies(user_id: 1))

    assert_equal '{"current_user":{"_cabby_gid":"gid://dummy/User/1"}}', answer["identifiers"]
    assert_equal [WELCOME], transmissions(answer)
    assert_equal "", answer["error_msg"]
  end

  test "the welcome carries the session id the server sent" do
    answer = rpc(:connect, { "env" => cable_env(cookie: login_cookies(user_id: 1)) }, "X-Cabby-Meta-Sid" => "sid-7")

    assert_equal [{ "type" => "welcome", "sid" => "sid-7" }], transmissions(answer)
  end

  test "the welcome carries the session id under the AnyCable header name too" do
    answer = rpc(:connect, { "env" => cable_env(cookie: login_cookies(user_id: 1)) }, "X-Anycable-Meta-Sid" => "sid-8")

    assert_equal [{ "type" => "welcome", "sid" => "sid-8" }], transmissions(answer)
  end

  test "without a session id the welcome has none" do
    answer = connect!(cookie: login_cookies(user_id: 1))

    assert_equal ['{"type":"welcome"}'], answer["transmissions"]
  end

  test "the session cookie identifies the user" do
    answer = connect!(cookie: login_cookies(session_user_id: 2))

    assert_equal '{"current_user":{"_cabby_gid":"gid://dummy/User/2"}}', answer["identifiers"]
  end

  test "an encrypted cookie is readable" do
    answer = connect!(cookie: login_cookies(user_id: 1, token: "t0k"))

    assert_equal({ "token" => '"t0k"' }, answer["env"]["cstate"])
  end

  test "request headers and query parameters are readable" do
    answer = connect!(cookie: login_cookies(user_id: 1), headers: { "x-tenant" => "acme" }, query: "visit=7")

    assert_equal '{"current_user":{"_cabby_gid":"gid://dummy/User/1"},"tenant":"acme","visit":7}', answer["identifiers"]
  end

  test "several identifiers of each kind" do
    answer = connect!(query: "anonymous=1&visit=42", headers: { "x-tenant" => "acme" })

    assert_equal({ "tenant" => "acme", "visit" => 42 }, JSON.parse(answer["identifiers"]))
  end

  test "an identifier string that looks like a GlobalID stays a string on later calls" do
    answer = connect!(query: "anonymous=1", headers: { "x-tenant" => "gid://dummy/User/1" })

    assert_equal '{"tenant":"gid://dummy/User/1"}', answer["identifiers"]

    id = identifier("ChatChannel", room: "lobby")
    performed = command("message", id, identifiers: answer["identifiers"], data: { "action" => "identity" },
                                       istate: { "room" => '"lobby"' })

    assert_equal({ "tenant" => "gid://dummy/User/1", "tenant_class" => "String" },
                 transmissions(performed).first["message"])
  end

  test "Global ID strings in identifiers stay strings on later calls, with no lookup" do
    id = identifier("ChatChannel", room: "lobby")
    assert_no_lookups do
      global_id_strings.each do |string|
        identifiers = connect!(query: "anonymous=1", headers: { "x-tenant" => string })["identifiers"]
        performed = command("message", id, identifiers: identifiers, data: { "action" => "identity" })

        assert_equal({ tenant: string }.to_json, identifiers)
        assert_equal({ "tenant" => string, "tenant_class" => "String" }, transmissions(performed).first["message"])
      end
    end
  end

  test "Global ID strings in the Rails session stay strings, with no lookup" do
    rack_env = Cabby::Rails::RPC::RackEnv
    assert_no_lookups do
      global_id_strings.each do |string|
        cookie = login_cookies(session_user_id: string)
        env = rack_env.build("ws://example.com/cable", "cookie" => cookie)

        assert_equal string, rack_env.with_session(env) { ActionDispatch::Request.new(env).session[:user_id] }
        assert_equal RpcHelpers::STATUS[:failure], rpc(:connect, "env" => cable_env(cookie: cookie))["status"],
                     "the string names no user"
      end
    end
  end

  test "nil identifiers are left out" do
    answer = connect!(query: "anonymous=1")

    assert_equal "{}", answer["identifiers"]
  end

  test "reject_unauthorized_connection answers failure with the disconnect message" do
    answer = rpc(:connect, "env" => cable_env(query: "reject=1", cookie: login_cookies(user_id: 1)))

    assert_equal RpcHelpers::STATUS[:failure], answer["status"]
    assert_equal [{ "type" => "disconnect", "reason" => "unauthorized", "reconnect" => false }], transmissions(answer)
    assert_equal "", answer["identifiers"]
  end

  test "a connection without a user is rejected" do
    answer = rpc(:connect, "env" => cable_env)

    assert_equal RpcHelpers::STATUS[:failure], answer["status"]
    assert_equal "disconnect", transmissions(answer).first["type"]
  end

  test "an exception in connect answers error and is reported" do
    answer = nil
    assert_error_reported(RuntimeError) do
      answer = rpc(:connect, "env" => cable_env(query: "raise=1"))
    end

    assert_equal RpcHelpers::STATUS[:error], answer["status"]
    assert_equal "connect failed", answer["error_msg"]
    assert_empty answer["transmissions"]
  end

  test "connection state set in connect is sent back" do
    answer = connect!(query: "anonymous=1&locale=fr")

    assert_equal({ "locale" => '"fr"' }, answer["env"]["cstate"])
  end

  test "the request carries the URL's host, path and scheme" do
    answer = rpc(:connect, "env" => { "url" => "wss://chat.example.com:8443/socket?anonymous=1",
                                      "headers" => { "REMOTE_ADDR" => "203.0.113.9" } })

    assert_equal RpcHelpers::STATUS[:success], answer["status"]
    connect = Events.wait_for(:connect)

    assert_equal "https://chat.example.com:8443/socket?anonymous=1", connect[:url]
    assert_equal "203.0.113.9", connect[:ip]
  end
end
