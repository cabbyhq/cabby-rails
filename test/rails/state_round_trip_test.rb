require "test_helper"

# Channel instances last one call: declared state goes to the server in the answer's env and
# comes back in the next request's env.
class StateRoundTripTest < ActionDispatch::IntegrationTest
  ALICE = '{"current_user":{"_cabby_gid":"gid://dummy/User/1"}}'.freeze

  setup { @id = identifier("ChatChannel", room: "lobby") }

  test "channel and connection state round-trip through the server" do
    subscribed = command("subscribe", @id, identifiers: ALICE)
    istate = subscribed["env"]["istate"]

    remembered = perform("remember", { "member" => 2, "settings" => { "b" => 1, "a" => 2 }, "locale" => "fr" },
                         istate: istate)

    assert_equal({ "member" => '{"_cabby_gid":"gid://dummy/User/2"}', "settings" => '{"a":2,"b":1}' },
                 remembered["env"]["istate"])
    assert_equal({ "locale" => '"fr"' }, remembered["env"]["cstate"])

    recalled = perform("recall", {}, istate: istate.merge(remembered["env"]["istate"]),
                                     cstate: remembered["env"]["cstate"])

    assert_equal({ "room" => "lobby", "member" => "bob", "settings" => { "a" => 2, "b" => 1 }, "locale" => "fr" },
                 transmissions(recalled).first["message"])
    assert_equal({}, recalled["env"]["istate"], "nothing changed")
    assert_equal({}, recalled["env"]["cstate"], "nothing changed")
  end

  test "client strings that look like GlobalIDs stay strings in channel and connection state" do
    gid = "gid://dummy/User/1"
    remembered = perform("remember", { "room" => gid, "locale" => gid }, istate: {})

    assert_equal({ "room" => gid.to_json }, remembered["env"]["istate"])
    assert_equal({ "locale" => gid.to_json }, remembered["env"]["cstate"])

    classes = perform("state_classes", {}, istate: remembered["env"]["istate"], cstate: remembered["env"]["cstate"])

    assert_equal({ "room" => "String", "locale" => "String" }, transmissions(classes).first["message"])
  end

  test "Global ID strings, alone or nested, go through the server and back with no lookup" do
    assert_no_lookups do
      global_id_strings.each do |string|
        sent = { "room" => string, "settings" => { "list" => [string], "pinned" => string }, "locale" => string }
        env = perform("remember", sent, identifiers: "{}", istate: {})["env"]
        recalled = perform("recall", {}, identifiers: "{}", istate: env["istate"], cstate: env["cstate"])

        assert_equal sent.merge("member" => nil), transmissions(recalled).first["message"]
        assert_equal({ "cstate" => {}, "istate" => {} }, recalled["env"], "nothing changed")
      end
    end
  end

  test "a value changed in place is sent back" do
    answer = perform("touch_settings", {}, istate: { "settings" => '{"a":1}' })

    assert_equal({ "settings" => '{"a":1,"seen":true}' }, answer["env"]["istate"])
  end

  test "nil removes a key" do
    answer = perform("remember", { "settings" => nil }, istate: { "settings" => '{"a":1}' })

    assert_equal({ "settings" => "" }, answer["env"]["istate"])
  end

  test "unrelated server state is left alone" do
    answer = perform("speak", { "text" => "hi" }, istate: { "room" => '"lobby"', "$p" => "presence" },
                                                  cstate: { "_s_" => "internal" })

    assert_equal({}, answer["env"]["istate"])
    assert_equal({}, answer["env"]["cstate"])
  end

  test "a rejected subscription sends back no channel state" do
    answer = command("subscribe", identifier("LateRejectChannel", room: "vault"), identifiers: ALICE)

    assert_equal({}, answer["env"]["istate"])
  end

  private

  def perform(action, data, istate:, cstate: nil, identifiers: ALICE)
    command("message", @id, identifiers: identifiers, data: data.merge("action" => action), istate: istate,
                            cstate: cstate)
  end
end
