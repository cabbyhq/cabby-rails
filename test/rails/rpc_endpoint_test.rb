require "test_helper"

# The Rack app itself: routing, authentication, the JSON envelope, limits, metadata and the
# context each call runs in.
class RpcEndpointTest < ActiveSupport::TestCase
  include RackRpcHelpers

  ANONYMOUS = { "env" => { "url" => "ws://example.com/cable?anonymous=1" } }.freeze

  test "the three calls answer JSON with an integer status" do
    %w[/connect /command /disconnect].each do |path|
      response = rack_post(path, {})

      assert_equal 200, response.status, path
      assert_equal "application/json", response.headers["content-type"]
      assert_kind_of Integer, json(response)["status"], path
    end
  end

  test "a connect answer has the contract's snake_case keys" do
    answer = json(rack_post("/connect", ANONYMOUS))

    assert_equal %w[env error_msg identifiers status transmissions], answer.keys.sort
    assert_equal 1, answer["status"]
  end

  test "unknown paths are 404" do
    ["/", "/connect/extra", "/subscribe", "/CONNECT", ""].each do |path|
      assert_equal 404, rack_post(path).status, path.inspect
    end
  end

  test "other methods are 405" do
    request = Rack::MockRequest.new(Cabby::Rails::RPC)

    %i[get put delete patch].each do |verb|
      response = request.public_send(verb, "/command")

      assert_equal 405, response.status, verb
      assert_equal "POST", response.headers["allow"]
    end
  end

  test "with a secret, a missing or wrong bearer is 401" do
    with_cabby_config(secret: "s3cret") do |config|
      assert_equal 401, rack_post("/connect", ANONYMOUS).status
      assert_equal 401, rack_post("/connect", ANONYMOUS, "HTTP_AUTHORIZATION" => "Bearer wrong").status
      assert_equal 401, rack_post("/connect", ANONYMOUS, "HTTP_AUTHORIZATION" => "Bearer #{config.rpc_bearer}x").status
      assert_equal 401, rack_post("/connect", ANONYMOUS, "HTTP_AUTHORIZATION" => config.rpc_bearer).status
      assert_equal 401, rack_post("/connect", ANONYMOUS, "HTTP_AUTHORIZATION" => "Bearer s3cret").status
    end
  end

  test "with a secret, the derived bearer is accepted" do
    with_cabby_config(secret: "s3cret") do |config|
      response = rack_post("/connect", ANONYMOUS, "HTTP_AUTHORIZATION" => "Bearer #{config.rpc_bearer}")

      assert_equal 200, response.status
    end
  end

  test "an explicit http_rpc_secret is the accepted bearer" do
    with_cabby_config(secret: "s3cret", http_rpc_secret: "explicit") do |config|
      assert_equal 200, rack_post("/connect", ANONYMOUS, "HTTP_AUTHORIZATION" => "Bearer explicit").status
      assert_equal 401, rack_post("/connect", ANONYMOUS,
                                  "HTTP_AUTHORIZATION" => "Bearer #{Cabby::Secrets.rpc_bearer(config.secret)}").status
    end
  end

  test "without a secret the endpoint is open in development and test" do
    %w[development test].each do |env|
      with_rails_env(env) { assert_equal 200, rack_post("/connect", ANONYMOUS).status, env }
    end
  end

  test "without a secret the endpoint refuses every call outside development and test and says why" do
    %w[production staging preview].each do |env|
      clear_log
      with_rails_env(env) { assert_equal 401, rack_post("/connect", ANONYMOUS).status, env }

      assert_match(/no CABBY_SECRET or CABBY_HTTP_RPC_SECRET .* outside development and test/, log_output, env)
    end
  end

  test "the boot log says why the endpoint refuses calls outside development and test" do
    %w[development test].each { |env| with_rails_env(env) { Cabby::Rails::RPC.check_configuration(Rails.logger) } }

    assert_empty log_output

    with_rails_env("staging") { Cabby::Rails::RPC.check_configuration(Rails.logger) }

    assert_match(/no CABBY_SECRET or CABBY_HTTP_RPC_SECRET .* outside development and test/, log_output)
  end

  test "a secret opens the endpoint to its bearer in any environment" do
    with_rails_env("staging") do
      with_cabby_config(secret: "s3cret") do |config|
        assert_equal 200, rack_post("/connect", ANONYMOUS, "HTTP_AUTHORIZATION" => "Bearer #{config.rpc_bearer}").status
      end
    end
  end

  test "a body that is not JSON is 400" do
    assert_equal 400, rack_post("/connect", "{not json").status
    assert_equal 400, rack_post("/connect", "[1, 2]").status
    assert_equal 400, rack_post("/connect", '"a string"').status
  end

  test "an empty body is an empty request" do
    response = rack_post("/disconnect", "")

    assert_equal 200, response.status
    assert_equal 1, json(response)["status"]
  end

  test "every request key is optional" do
    assert_equal 2, json(rack_post("/connect", {}))["status"], "no url, no cookies: the connection is rejected"
    assert_equal 0, json(rack_post("/command", {}))["status"], "no command"
    assert_equal 1, json(rack_post("/disconnect", { "env" => nil }))["status"]
  end

  test "a body over the limit is 413" do
    with_cabby_config do |config|
      config.rpc_max_body_size = 64
      large = { "env" => { "url" => "ws://example.com/cable?anonymous=1&pad=#{"x" * 64}" } }.to_json

      assert_equal 413, rack_post("/connect", large).status
      assert_equal 413, rack_post("/connect", large, "CONTENT_LENGTH" => nil).status

      assert_equal 200, rack_post("/connect", "{}").status
    end
  end

  test "a declared length over the limit is refused before reading" do
    with_cabby_config do |config|
      config.rpc_max_body_size = 64
      input = Object.new
      def input.read(*) = raise("the body was read")

      response = Cabby::Rails::RPC.call(Rack::MockRequest.env_for("/connect", method: "POST", input: "")
        .merge("CONTENT_LENGTH" => "65", "rack.input" => input))

      assert_equal 413, response[0]
    end
  end

  test "the session id comes from the x-cabby-meta header first" do
    rack_post("/connect", ANONYMOUS, "HTTP_X_CABBY_META_SID" => "cabby-sid", "HTTP_X_ANYCABLE_META_SID" => "other")

    assert_match(/\[sid=cabby-sid\].*connected with tags/, log_output)
    refute_match(/sid=other/, log_output)
  end

  test "a signed sid stays intact in the welcome and only the id appears in log tags and events" do
    calls = []
    subscriber = ActiveSupport::Notifications.subscribe("rpc.cabby") { |*, payload| calls << payload }
    response = rack_post("/connect", ANONYMOUS, "HTTP_X_CABBY_META_SID" => "sid-7--restore-token")

    assert_equal({ "type" => "welcome", "sid" => "sid-7--restore-token" },
                 JSON.parse(json(response)["transmissions"].first))
    assert_match(/\[sid=sid-7\].*connected with tags/, log_output)
    refute_includes log_output, "restore-token"
    assert_equal [{ call: "connect", sid: "sid-7" }], calls
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  test "the session id falls back to the x-anycable-meta header" do
    rack_post("/connect", ANONYMOUS, "HTTP_X_ANYCABLE_META_SID" => "fallback-sid")

    assert_match(/\[sid=fallback-sid\].*connected with tags/, log_output)
  end

  test "each call runs inside the Rails executor" do
    rack_post("/connect", ANONYMOUS)

    assert Events.wait_for(:connect)[:executor]
  end

  test "with reloading enabled each call runs inside the reloader" do
    config = Rails.application.config
    reloader = Rails.application.reloader
    previous = [config.enable_reloading, reloader.check]
    checks = 0
    config.enable_reloading = true
    reloader.check = lambda do
      checks += 1
      false
    end

    rack_post("/connect", ANONYMOUS)

    assert_equal 1, checks, "the reloader checked for changed code before the call"
  ensure
    config.enable_reloading, reloader.check = previous
  end

  test "a connection class that cannot be built answers error, not a server error" do
    config = ActionCable.server.config
    previous = config.connection_class
    broken = Class.new(ApplicationCable::Connection) { define_method(:initialize) { |*| raise "cannot build" } }
    config.connection_class = -> { broken }

    %w[/connect /command /disconnect].each do |path|
      response = nil
      assert_error_reported(RuntimeError) { response = rack_post(path, { "command" => "subscribe" }) }

      assert_equal 200, response.status, path
      assert_equal({ "status" => 0, "error_msg" => "cannot build" }, json(response).slice("status", "error_msg"), path)
    end
  ensure
    config.connection_class = previous
  end

  test "calls run concurrently without sharing state" do
    threads = Array.new(8) do |i|
      Thread.new do
        payload = { "env" => { "url" => "ws://example.com/cable?anonymous=1&visit=#{i}" } }
        json(rack_post("/connect", payload))
      end
    end

    identifiers = threads.map(&:value).map { |answer| JSON.parse(answer["identifiers"]) }

    assert_equal((0...8).to_a, identifiers.map { |ids| ids["visit"] })
  end
end
