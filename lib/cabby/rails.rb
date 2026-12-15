require "rails"
require "action_cable"
require "global_id/railtie"
require "cabby"
require "cabby/rails/serializer"
require "cabby/rails/identifiers"
require "cabby/rails/state"
require "cabby/rails/rpc"
require "cabby/rails/channel"
require "cabby/rails/remote_connections"
require "cabby/rails/helper"
require "cabby/rails/broadcast_options"
require "cabby/rails/socket_id"
require "cabby/rails/turbo_stream_since"
require "cabby/rails/wiring"
require "cabby/rails/railtie"
require "cabby/rails/engine"

module Cabby
  module Rails
    SID_KEY = :cabby_rails_sid
    EXCLUDED_SOCKET_KEY = :cabby_rails_excluded_socket

    # The session id of the client being served: the one of the RPC call being handled, or
    # the X-Socket-ID header of the HTTP request, without a restore token (nil outside both).
    def self.current_sid = ActiveSupport::IsolatedExecutionState[SID_KEY]

    def self.with_sid(sid, &) = isolated(SID_KEY, sid, &)

    # Broadcasts made through Action Cable inside the block (ActionCable.server.broadcast,
    # broadcast_to, Turbo's broadcast_*_to) skip the client with this session id, by default
    # the current one.
    def self.broadcasting_to_others(socket_id: current_sid, &) = isolated(EXCLUDED_SOCKET_KEY, socket_id, &)

    # The session id those broadcasts skip just now (nil when they reach everyone).
    def self.excluded_socket = ActiveSupport::IsolatedExecutionState[EXCLUDED_SOCKET_KEY]

    # Sets the bare session id for the length of the block, on this thread or fiber only.
    def self.isolated(key, value)
      previous = ActiveSupport::IsolatedExecutionState[key]
      ActiveSupport::IsolatedExecutionState[key] = SessionId.bare(value)
      yield
    ensure
      ActiveSupport::IsolatedExecutionState[key] = previous
    end
    private_class_method :isolated
  end
end
