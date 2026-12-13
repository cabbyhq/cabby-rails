require "cabby/rails/version"
require "cabby/errors"
require "cabby/secrets"
require "cabby/config"
require "cabby/broadcast"
require "cabby/signed_streams"
require "cabby/jwt"

module Cabby
  BROADCASTER_LOCK = Mutex.new

  class << self
    def config
      @config ||= Config.new
    end

    # A new config gets a new broadcaster, built from it when first used.
    def config=(config)
      previous = @broadcaster
      @broadcaster = nil
      @config = config
      previous.shutdown if previous.respond_to?(:shutdown)
    end

    def configure
      yield config
    end

    def broadcaster
      @broadcaster || BROADCASTER_LOCK.synchronize { @broadcaster ||= Broadcast.build(config) }
    end

    attr_writer :broadcaster

    # Sends `data` to everyone subscribed to `stream`. Options go into the message's meta:
    # `exclude_socket:` (a session id, such as `Cabby::Rails.current_sid`) skips that client,
    # `transient: true` keeps the message out of the stream's history.
    def broadcast(stream, data, **)
      broadcaster.broadcast(JSON.generate(Broadcast.message(stream, data, **)))
    end

    # Several messages in one request: each a Hash with :stream, :data and the options above.
    def broadcast_batch(messages)
      return if messages.empty?

      batch = messages.map do |m|
        m = m.to_h.symbolize_keys
        Broadcast.message(m.delete(:stream), m.delete(:data), **m)
      end
      broadcaster.broadcast(JSON.generate(batch))
    end

    # Closes the connections whose identifiers string (as /connect answered it) is `identifier`.
    # Through the broadcaster's `remote_disconnect` where it has one (the http broadcaster's
    # sends the command again when Cabby could not keep it).
    def disconnect(identifier, reconnect: true)
      json = JSON.generate(Broadcast.disconnect_command(identifier, reconnect: reconnect))
      broadcaster.respond_to?(:remote_disconnect) ? broadcaster.remote_disconnect(json) : broadcaster.broadcast(json)
    end

    private

    # `key`, or a configuration error naming the settings (and their variables) that give one.
    def required_key(key, purpose, *settings)
      return key if key

      variables = settings.map { |name| Config::SETTINGS.fetch(name).first.first }
      raise ConfigurationError, "#{purpose} needs #{settings.join(" or ")} (#{variables.join(", ")})"
    end
  end
end
