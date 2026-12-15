require "test_helper"

class CurrentSidTest < ActionDispatch::IntegrationTest
  test "application code sees only the session id in request and broadcast scopes" do
    Cabby::Rails.with_sid("sid-1--token") do
      assert_equal "sid-1", Cabby::Rails.current_sid
      Cabby::Rails.broadcasting_to_others(socket_id: "req---token") do
        assert_equal "req-", Cabby::Rails.excluded_socket
      end
    end
    assert_nil Cabby::SessionId.bare("--token")
    assert_equal "sid-1", Cabby::SessionId.bare("sid-1--a--b")
    assert_equal "sid-1", Cabby::SessionId.bare("sid-1\xFF--token".dup.force_encoding(Encoding::UTF_8))
  end

  test "the session id of the call is available to app code and cleared after it" do
    assert_nil Cabby::Rails.current_sid

    answer = rpc(:command, { "command" => "message", "identifier" => identifier("ChatChannel", room: "lobby"),
                             "connection_identifiers" => "{}", "data" => { action: "whoami" }.to_json,
                             "env" => cable_env(istate: { "room" => '"lobby"' }) },
                 "X-Anycable-Meta-Sid" => "sid-42")

    assert_equal "sid-42", transmissions(answer).first.dig("message", "sid")
    assert_nil Cabby::Rails.current_sid
  end
end
