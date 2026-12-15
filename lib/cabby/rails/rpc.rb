require "json"
require "active_support/security_utils"

module Cabby
  module Rails
    # The Rack app Cabby calls over HTTP: `mount Cabby::Rails::RPC => "/_cabby"`.
    class RPC
      ERROR = 0
      SUCCESS = 1
      FAILURE = 2

      HANDLERS = { "/connect" => :Connect, "/command" => :Command, "/disconnect" => :Disconnect }.freeze

      REFUSED_WITHOUT_SECRET = "Cabby: no CABBY_SECRET or CABBY_HTTP_RPC_SECRET is configured, so the RPC " \
                               "endpoint refuses every call outside development and test. Give the app and the " \
                               "cabby server the same secret.".freeze

      class << self
        def call(env) = new(Cabby.config).call(env)

        def check_configuration(logger)
          logger.error(REFUSED_WITHOUT_SECRET) if refuses_everything?(Cabby.config)
        end

        # Without a secret anyone who reaches the endpoint could act as any user, and a staging
        # or preview environment is as reachable as production.
        def refuses_everything?(config) = config.rpc_bearer.nil? && !::Rails.env.local?
      end

      def initialize(config)
        @config = config
      end

      def call(env)
        handler = HANDLERS[env["PATH_INFO"]]
        return plain(404, "Not Found") unless handler
        return plain(405, "Method Not Allowed", "allow" => "POST") unless env["REQUEST_METHOD"] == "POST"
        return plain(401, "Unauthorized") unless authorized?(env)

        body = read_body(env)
        return plain(413, "Content Too Large") unless body

        payload = parse(body)
        return plain(400, "Bad Request") unless payload

        welcome_sid = Metadata.new(env).sid
        sid = SessionId.bare(welcome_sid)
        answer = ActiveSupport::Notifications.instrument("rpc.cabby", call: handler.to_s.downcase, sid: sid) do
          within_app(sid) { RPC.const_get(handler).new(payload, welcome_sid: welcome_sid).call }
        end
        [200, { "content-type" => "application/json" }, [JSON.generate(answer)]]
      end

      private

      def authorized?(env)
        expected = @config.rpc_bearer
        if expected.nil?
          return true if ::Rails.env.local?

          ::Rails.logger.error(REFUSED_WITHOUT_SECRET)
          return false
        end

        token = env["HTTP_AUTHORIZATION"].to_s[/\ABearer (.+)\z/, 1]
        !token.nil? && ActiveSupport::SecurityUtils.secure_compare(token, expected)
      end

      # nil when the body is over the limit; a declared length is checked before reading.
      def read_body(env)
        limit = @config.rpc_max_body_size
        length = env["CONTENT_LENGTH"].to_s
        return if !length.empty? && length.to_i > limit

        input = env["rack.input"]
        return "" unless input

        body = input.read(limit + 1) || ""
        body if body.bytesize <= limit
      end

      def parse(body)
        return {} if body.strip.empty?

        payload = JSON.parse(body)
        payload if payload.is_a?(Hash)
      rescue JSON::ParserError
        nil
      end

      def within_app(sid, &block)
        app = ::Rails.application
        wrapper = app.config.reloading_enabled? ? app.reloader : app.executor
        wrapper.wrap { Cabby::Rails.with_sid(sid) { LogTags.with(sid ? ["sid=#{sid}"] : [], &block) } }
      end

      def plain(status, text, headers = {})
        [status, { "content-type" => "text/plain" }.merge(headers), [text]]
      end
    end
  end
end

require "cabby/rails/rpc/metadata"
require "cabby/rails/rpc/log_tags"
require "cabby/rails/rpc/compat"
require "cabby/rails/compatibility/rules"
require "cabby/rails/rpc/socket"
require "cabby/rails/rpc/server"
require "cabby/rails/rpc/rack_env"
require "cabby/rails/rpc/channel_streams"
require "cabby/rails/rpc/handler"
require "cabby/rails/rpc/connect"
require "cabby/rails/rpc/command"
require "cabby/rails/rpc/disconnect"
