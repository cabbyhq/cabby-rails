ENV["RAILS_ENV"] = "test"

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require_relative "dummy/config/environment"
require "rails/test_help"
require "rack/mock"
require "support/global_id_lookups"

# What the dummy app booted with (its config/cabby.yml); tests then set what they need, and
# nothing comes from the developer's shell.
BOOT_CABBY_CONFIG = Cabby.config
Cabby.config = Cabby::Config.new({})

module CabbyTestHelpers
  def with_cabby_config(env = {}, **settings)
    previous = Cabby.config
    config = Cabby::Config.new(env)
    settings.each { |name, value| config.public_send(:"#{name}=", value) }
    Cabby.config = config
    yield config
  ensure
    Cabby.config = previous
  end

  def with_rails_env(name)
    previous = Rails.env
    Rails.env = name
    yield
  ensure
    Rails.env = previous
  end

  # Waits for the block to be true; after `timeout` seconds, fails with `what` and the text
  # `details` returns (a log, for example).
  def wait_until(what, timeout: 10, details: -> {})
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until yield
      if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        flunk "timed out waiting for #{what}:\n#{details.call}"
      end
      sleep 0.05
    end
  end

  def log_output = Dummy::LOG.string

  def clear_log
    Dummy::LOG.truncate(0)
    Dummy::LOG.rewind
  end
end

# Calls the Rack app directly, outside the Rails middleware stack.
module RackRpcHelpers
  def rack_post(path, body = "{}", headers = {})
    body = body.to_json unless body.is_a?(String)
    Rack::MockRequest.new(Cabby::Rails::RPC).post(path, { input: body, "CONTENT_TYPE" => "application/json" }
      .merge(headers))
  end

  def json(response) = JSON.parse(response.body)
end

# Calls the endpoint through the dummy app's routes, as Cabby does.
module RpcHelpers
  STATUS = { error: 0, success: 1, failure: 2 }.freeze

  def rpc(path, payload = {}, headers = {})
    post "/_cabby/#{path}", params: payload.to_json, headers: { "CONTENT_TYPE" => "application/json" }.merge(headers)
    assert_equal 200, response.status, response.body
    JSON.parse(response.body)
  end

  # The Cookie header a browser sends after the dummy app's login sets the given cookies.
  def login_cookies(**params)
    get "/login", params: params
    Array(response.headers["Set-Cookie"]).flat_map { |c| c.split("\n") }.map { |c| c.split(";").first }.join("; ")
  ensure
    reset!
  end

  def cable_env(query: nil, cookie: nil, headers: {}, cstate: nil, istate: nil)
    env = { "url" => "ws://example.com/cable#{"?#{query}" if query}", "headers" => headers.dup }
    env["headers"]["cookie"] = cookie if cookie
    env["cstate"] = cstate if cstate
    env["istate"] = istate if istate
    env
  end

  def connect!(**env_options)
    answer = rpc(:connect, "env" => cable_env(**env_options))
    assert_equal STATUS[:success], answer["status"], answer.inspect
    answer
  end

  def identifier(channel, **params) = { channel: channel }.merge(params).to_json

  def command(name, channel_identifier, identifiers:, data: nil, **env_options)
    payload = { "command" => name, "identifier" => channel_identifier, "connection_identifiers" => identifiers,
                "env" => cable_env(**env_options) }
    payload["data"] = data.to_json if data
    rpc(:command, payload)
  end

  def transmissions(answer) = answer.fetch("transmissions").map { |t| JSON.parse(t) }
end

module ActiveSupport
  class TestCase
    include CabbyTestHelpers
    include GlobalIdLookups::Helpers

    setup do
      Events.clear
      clear_log
    end
  end
end

module ActionDispatch
  class IntegrationTest
    include RpcHelpers
  end
end
