module Cabby
  module Rails
    # Rack middleware the Railtie adds to the app's stack: the X-Socket-ID header of a request
    # (the browser client's sessionId) is the current session id while the app handles it, so a
    # broadcast with `to_others: true` skips the browser that sent the request. The value is put
    # back when the request ends; work the request hands to a job does not carry it.
    class SocketId
      HEADER = "HTTP_X_SOCKET_ID".freeze

      def initialize(app)
        @app = app
      end

      def call(env)
        Rails.with_sid(env[HEADER]) do
          # Older clients can send the full welcome sid. Keep only the id in the request too.
          env[HEADER] = Rails.current_sid.to_s if env.key?(HEADER)
          @app.call(env)
        end
      end
    end
  end
end
