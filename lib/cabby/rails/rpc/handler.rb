require "concurrent/map"

module Cabby
  module Rails
    class RPC
      # One RPC call: builds the app's connection for the request's env and answers with what
      # the app's code did.
      class Handler
        def initialize(payload, welcome_sid:)
          @welcome_sid = welcome_sid
          @payload = payload
          env = hash(payload["env"])
          @url = env["url"].to_s
          @headers = hash(env["headers"])
          @cstate = hash(env["cstate"])
          @istate = hash(env["istate"])
        end

        def call
          @rack_env = RackEnv.build(@url, @headers)
          RackEnv.with_session(@rack_env) { perform }
        end

        private

        def connection
          @connection ||= begin
            @socket = Socket.new(@rack_env)
            connection = ::ActionCable.server.config.connection_class.call.new(server, @rack_env)
            Compat.attach_socket(connection, @socket)
            connection.cabby_state = State::Store.new(@cstate)
            connection
          end
        end

        def socket
          connection
          @socket
        end

        def server = @server ||= Server.new

        def build_channel(identifier, istate)
          params = channel_params(identifier)
          channel_class = params && params[:channel].to_s.safe_constantize
          return unless channel_class.is_a?(Class) && channel_class < ::ActionCable::Channel::Base

          channel_class.new(connection, identifier, params).tap do |channel|
            channel.extend(ChannelStreams)
            channel.cabby_state = State::Store.new(istate)
          end
        end

        def channel_params(identifier)
          params = ActiveSupport::JSON.decode(identifier.to_s)
          params.with_indifferent_access if params.is_a?(Hash)
        rescue JSON::ParserError
          nil
        end

        def report(error)
          logger.error("Cabby RPC: #{error.class}: #{error.message}")
          ::Rails.error.report(error, handled: false, source: "cabby.rpc")
        end

        def logger = ::Rails.logger

        def hash(value) = value.is_a?(Hash) ? value : {}
      end
    end
  end
end
