require "json"
require "active_support"
require "active_support/json"
require "cabby/session_id"

module Cabby
  # The JSON the server takes from every broadcaster: one message, an array of messages, or a
  # remote command.
  module Broadcast
    ADAPTERS = {
      "http" => "Cabby::Broadcast::HTTP",
      "postgres" => "Cabby::Broadcast::Postgres",
      "redisx" => "Cabby::Broadcast::Redisx",
      "redis" => "Cabby::Broadcast::Redis",
      "nats" => "Cabby::Broadcast::NATS"
    }.freeze

    module_function

    # `data` reaches clients as the message: a String is sent as it is, anything else is
    # encoded once, the way Action Cable encodes what it broadcasts.
    def message(stream, data, exclude_socket: nil, transient: nil)
      meta = {}
      sid = SessionId.bare(exclude_socket)
      meta[:exclude_socket] = sid if sid
      meta[:transient] = true if transient
      message = { stream: stream.to_s, data: data.is_a?(String) ? data : ActiveSupport::JSON.encode(data) }
      message[:meta] = meta unless meta.empty?
      message
    end

    def disconnect_command(identifier, reconnect:)
      { command: "disconnect", payload: { identifier: identifier, reconnect: reconnect ? true : false } }
    end

    def build(config)
      name = config.broadcast_adapter
      class_name = ADAPTERS.fetch(name) do
        raise ConfigurationError, "unknown broadcast_adapter #{name.inspect} (use one of #{ADAPTERS.keys.join(", ")})"
      end
      require "cabby/broadcast/#{name}"
      Object.const_get(class_name).from_config(config)
    end

    # Client libraries are the app's own: they are loaded only for the broadcaster in use.
    def require_library(path, gem_name, broadcaster)
      require path
    rescue LoadError
      raise ConfigurationError, "the #{broadcaster} broadcaster needs the #{gem_name} gem: add it to the Gemfile"
    end
  end
end

# The default broadcaster needs nothing beyond the standard library.
require "cabby/broadcast/http"
