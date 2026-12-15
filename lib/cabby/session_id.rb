require "active_support/core_ext/object/blank"

module Cabby
  # A welcome sid can include a restore token after the session id. Only the WebSocket
  # client needs the full value to reconnect.
  module SessionId
    def self.bare(value)
      return unless value

      sid = value.to_s
      sid = sid.scrub("") unless sid.valid_encoding?
      if (last = sid.rindex("--"))
        head = sid[0, last]
        first = head.index("--")
        sid = first ? head[0, first] : head
      end
      sid.presence
    end
  end
end
