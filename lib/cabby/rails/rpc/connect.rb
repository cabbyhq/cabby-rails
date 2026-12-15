module Cabby
  module Rails
    class RPC
      # POST /connect: runs the connection's `connect`.
      class Connect < Handler
        private

        def perform
          begin
            connection.connect if connection.respond_to?(:connect)
          rescue ::ActionCable::Connection::Authorization::UnauthorizedError
            connection.close(reason: Compat::UNAUTHORIZED, reconnect: false)
          end
          return answer(FAILURE) if socket.closed?

          connection.transmit(welcome)
          answer(SUCCESS, identifiers: Identifiers.dump(connection), cstate: connection.cabby_state.changes)
        rescue StandardError => e
          report(e)
          answer(ERROR, error_msg: e.message, transmissions: [])
        end

        # The session id lets a client on the extended protocol restore its session after a
        # reconnect; it is there when the server sent one.
        def welcome
          @welcome_sid.present? ? { type: Compat::WELCOME, sid: @welcome_sid } : { type: Compat::WELCOME }
        end

        def answer(status, identifiers: "", error_msg: "", cstate: {}, transmissions: socket.transmissions)
          { status: status, identifiers: identifiers, transmissions: transmissions, error_msg: error_msg,
            env: { cstate: cstate } }
        end
      end
    end
  end
end
