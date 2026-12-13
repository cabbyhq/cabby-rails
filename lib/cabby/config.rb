require "active_support/configuration_file"

module Cabby
  # Settings come from config/cabby.yml, then CABBY_* variables, then assignments in code
  # (Cabby.configure), each layer over the one before. Where the server reads the same variable,
  # the gem reads it too and defaults to the server's own default, so one environment
  # configures both sides.
  class Config
    # The server's default stream, channel and subject name for broadcasts.
    SERVER_BROADCAST_NAME = "__anycable__".freeze

    # The server caps an RPC answer at 16 MiB by default; requests get the same bound.
    DEFAULT_RPC_MAX_BODY_SIZE = 16 * 1024 * 1024

    # How long a token from Cabby.jwt is valid, in seconds.
    DEFAULT_JWT_TTL = 3600

    # name => [environment variables in order, default, kind]
    SETTINGS = {
      secret: [%w[CABBY_SECRET], nil, :secret],
      http_rpc_secret: [%w[CABBY_HTTP_RPC_SECRET], nil, :secret],
      broadcast_key: [%w[CABBY_BROADCAST_KEY], nil, :secret],
      streams_secret: [%w[CABBY_STREAMS_SECRET], nil, :secret],
      turbo_streams_secret: [%w[CABBY_TURBO_STREAMS_SECRET], nil, :secret],
      jwt_secret: [%w[CABBY_JWT_SECRET], nil, :secret],
      jwt_param: [%w[CABBY_JWT_PARAM], "jid", :string],
      jwt_ttl: [%w[CABBY_JWT_TTL], DEFAULT_JWT_TTL, :integer],
      turbo_streams: [%w[CABBY_TURBO_STREAMS], true, :boolean],
      turbo_streams_since: [%w[CABBY_TURBO_STREAMS_SINCE], false, :boolean],
      url: [%w[CABBY_URL], nil, :string],
      broadcast_adapter: [%w[CABBY_BROADCAST_ADAPTER], "http", :adapter],
      broadcast_url: [%w[CABBY_BROADCAST_URL], nil, :string],
      broadcast_open_timeout: [%w[CABBY_BROADCAST_OPEN_TIMEOUT], 2.0, :float],
      broadcast_read_timeout: [%w[CABBY_BROADCAST_READ_TIMEOUT], 5.0, :float],
      postgres_schema: [%w[CABBY_POSTGRES_SCHEMA], "public", :string],
      postgres_table_prefix: [%w[CABBY_POSTGRES_TABLE_PREFIX], "cabby_", :may_be_empty],
      redis_url: [%w[CABBY_REDIS_URL REDIS_URL], "redis://localhost:6379", :string],
      redisx_stream: [%w[CABBY_REDISX_STREAM], SERVER_BROADCAST_NAME, :string],
      redis_channel: [%w[CABBY_REDIS_CHANNEL], SERVER_BROADCAST_NAME, :string],
      nats_servers: [%w[CABBY_NATS_SERVERS], "nats://127.0.0.1:4222", :string],
      nats_channel: [%w[CABBY_NATS_CHANNEL], SERVER_BROADCAST_NAME, :string],
      rpc_max_body_size: [%w[CABBY_RPC_MAX_BODY_SIZE], DEFAULT_RPC_MAX_BODY_SIZE, :integer]
    }.freeze

    # The value the server reads as "turned off".
    NONE = "none".freeze
    TRUE_WORDS = %w[1 true yes on].freeze
    FALSE_WORDS = %w[0 false no off].freeze

    def initialize(env = ENV)
      @env = env
      @assigned = {}
      @file = {}
    end

    SETTINGS.each_key do |name|
      define_method(name) { setting(name) }
      define_method(:"#{name}=") { |value| @assigned[name] = value }
    end

    # Reads the section of `environment` from a YAML file (ERB evaluated, aliases allowed, a
    # `shared` section merged in, as Rails' config_for does). A missing file is fine; an unknown
    # key is an error, so a mistyped secret name does not pass silently.
    def load_file(path, environment)
      return self unless File.exist?(path)

      sections = ActiveSupport::ConfigurationFile.parse(path)
      raise ConfigurationError, "#{path}: expected a mapping of environments" unless sections.is_a?(Hash)

      section = merged_section(path, sections, environment.to_s)
      unknown = section.keys.map(&:to_s) - SETTINGS.keys.map(&:to_s)
      unless unknown.empty?
        raise ConfigurationError, "#{path}: unknown setting #{unknown.join(", ")} " \
                                  "(known settings: #{SETTINGS.keys.join(", ")})"
      end

      @file = section.to_h { |key, value| [key.to_sym, value] }
      self
    end

    # The bearer Cabby sends on RPC calls: the explicit RPC secret, or the one derived from the
    # application secret, as the server does. An explicit "none" turns it off on both sides.
    def rpc_bearer = explicit_or_derived(:http_rpc_secret) { |secret| Secrets.rpc_bearer(secret) }

    # The bearer the server expects on broadcasts, derived the same way.
    def broadcast_bearer = explicit_or_derived(:broadcast_key) { |secret| Secrets.broadcast_key(secret) }

    # The key the server verifies tokens with: --jwt_secret, else the application secret itself.
    def jwt_key = explicit_or_derived(:jwt_secret) { |secret| secret }

    # The server serves broadcasts on its main port when they are authenticated, and on 8090
    # when they are not.
    def broadcast_url
      setting(:broadcast_url) ||
        (broadcast_bearer ? "http://localhost:8080/_broadcast" : "http://localhost:8090/_broadcast")
    end

    # The keys the server verifies signed stream names with: --streams_secret, else the
    # application secret; Turbo's: --turbo_streams_secret, else that same key. "none" turns a
    # key off, with no fallback, as on the server.
    def streams_key = explicit_or_derived(:streams_secret) { |secret| secret }

    def turbo_streams_key = explicit_or(:turbo_streams_secret) { streams_key }

    # The keys set here, from any layer ("none" included), as the variables the server reads
    # them from, for a server the app starts (the Puma plugin) in its environment: a key kept in
    # the credentials reaches it, and a key unset here while its variable is set (nil in code)
    # is unset for the server too.
    def server_env
      SETTINGS.filter_map do |name, (variables, _, kind)|
        next unless kind == :secret

        variable = variables.first
        value = raw_text(name)
        if !value.empty? then [variable, value]
        elsif @env.key?(variable) then [variable, nil]
        end
      end.to_h
    end

    private

    def merged_section(path, sections, environment)
      [sections["shared"], sections[environment]].compact.each_with_object({}) do |part, merged|
        raise ConfigurationError, "#{path}: the #{environment} section must be a mapping" unless part.is_a?(Hash)

        merged.merge!(part)
      end
    end

    # The explicit setting; nil when it is "none"; else what the block gives.
    def explicit_or(explicit)
      return setting(explicit) if setting(explicit)
      return if raw_text(explicit) == NONE

      yield
    end

    # The explicit setting, else one derived from the application secret.
    def explicit_or_derived(explicit) = explicit_or(explicit) { yield secret if secret }

    def setting(name)
      _, default, kind = SETTINGS.fetch(name)
      value = raw(name)
      return default if value.nil?

      normalized = normalize(name, value, kind)
      normalized.nil? ? default : normalized
    end

    def raw_text(name) = raw(name).to_s.strip

    # A blank variable counts as unset (except where an empty value means something), so the
    # file below it still applies.
    def raw(name)
      @assigned.fetch(name) do
        variables, _, kind = SETTINGS.fetch(name)
        from_env = variables.lazy.map { |variable| @env[variable] }.find do |value|
          !value.nil? && (kind == :may_be_empty || !value.strip.empty?)
        end
        from_env.nil? ? @file[name] : from_env
      end
    end

    def normalize(name, value, kind)
      case kind
      when :float then Float(value)
      when :integer then Integer(value)
      when :boolean then boolean(name, value)
      when :may_be_empty then value.to_s.strip
      when :adapter then value.to_s.split(",").map { |a| a.strip.downcase }.reject(&:empty?).first
      else text(value, kind)
      end
    end

    def text(value, kind)
      text = value.to_s.strip
      text unless text.empty? || (kind == :secret && text == NONE)
    end

    def boolean(name, value)
      return value if [true, false].include?(value)

      word = value.to_s.strip.downcase
      return true if TRUE_WORDS.include?(word)
      return false if FALSE_WORDS.include?(word)
      return if word.empty?

      raise ConfigurationError, "#{name} must be true or false, not #{value.inspect}"
    end
  end
end
