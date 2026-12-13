require "test_helper"
require "tmpdir"

# config/cabby.yml: per environment, ERB, the lowest layer under CABBY_* and Cabby.configure.
class ConfigFileTest < Minitest::Test
  def test_the_section_of_the_environment
    config = config_with(<<~YAML, "production")
      development:
        url: ws://localhost:8080/cable
      production:
        url: wss://cabby.example.com/cable
        broadcast_adapter: redisx
    YAML

    assert_equal "wss://cabby.example.com/cable", config.url
    assert_equal "redisx", config.broadcast_adapter
  end

  def test_erb_is_evaluated
    config = config_with(<<~YAML, "test")
      test:
        broadcast_url: http://<%= ["cabby", "internal"].join(".") %>:8080/_broadcast
        broadcast_read_timeout: <%= 1 + 2 %>
    YAML

    assert_equal "http://cabby.internal:8080/_broadcast", config.broadcast_url
    assert_in_delta 3.0, config.broadcast_read_timeout
  end

  def test_a_default_block_with_an_alias
    config = config_with(<<~YAML, "staging")
      default: &default
        postgres_schema: realtime
        turbo_streams: false
      staging:
        <<: *default
        postgres_table_prefix: staging_
    YAML

    assert_equal "realtime", config.postgres_schema
    assert_equal "staging_", config.postgres_table_prefix
    assert_equal false, config.turbo_streams
  end

  def test_the_file_is_the_lowest_layer
    file = <<~YAML
      test:
        broadcast_url: http://from-file/_broadcast
        redis_url: redis://from-file:6379
        nats_channel: from-file
    YAML
    config = config_with(file, "test", "CABBY_BROADCAST_URL" => "http://from-env/_broadcast",
                                       "CABBY_REDIS_URL" => "redis://from-env:6379")
    config.redis_url = "redis://from-code:6379"

    assert_equal "http://from-env/_broadcast", config.broadcast_url
    assert_equal "redis://from-code:6379", config.redis_url
    assert_equal "from-file", config.nats_channel
  end

  def test_an_empty_value_from_erb_is_unset
    config = config_with(<<~YAML, "test", {})
      test:
        secret: <%= nil %>
    YAML

    assert_nil config.secret
  end

  def test_a_missing_file_is_fine
    config = Cabby::Config.new({})
    config.load_file(File.join(Dir.tmpdir, "cabby-no-such-file-#{Process.pid}.yml"), "test")

    assert_equal "http", config.broadcast_adapter
  end

  def test_a_missing_section_is_fine
    assert_equal "http", config_with("production:\n  broadcast_adapter: nats\n", "test").broadcast_adapter
  end

  def test_an_unknown_key_names_the_key_and_the_known_ones
    error = assert_raises(Cabby::ConfigurationError) { config_with("test:\n  secert: x\n", "test") }

    assert_match(/secert/, error.message)
    assert_match(/known settings: .*secret.*broadcast_url/, error.message)
  end

  def test_a_file_that_is_not_a_mapping_is_refused
    assert_raises(Cabby::ConfigurationError) { config_with("- one\n- two\n", "test") }
    assert_raises(Cabby::ConfigurationError) { config_with("test: just a string\n", "test") }
  end

  def test_every_setting_has_its_variable
    Cabby::Config::SETTINGS.each do |name, (variables, _default, kind)|
      value = sample(kind)
      config = Cabby::Config.new(variables.first => value.to_s)

      assert_equal value, config.public_send(name), "#{name} from #{variables.first}"
    end
  end

  def test_the_new_settings_and_their_defaults
    config = Cabby::Config.new({})

    assert_nil config.url
    assert_nil config.streams_secret
    assert_nil config.turbo_streams_secret
    assert_equal true, config.turbo_streams
    assert_equal 16 * 1024 * 1024, config.rpc_max_body_size
  end

  def test_the_stream_keys_fall_back_as_on_the_server
    assert_nil Cabby::Config.new({}).streams_key
    assert_nil Cabby::Config.new({}).turbo_streams_key
    only_secret = Cabby::Config.new("CABBY_SECRET" => "app")

    assert_equal "app", only_secret.streams_key
    assert_equal "app", only_secret.turbo_streams_key
    streams = Cabby::Config.new("CABBY_SECRET" => "app", "CABBY_STREAMS_SECRET" => "streams")

    assert_equal "streams", streams.streams_key
    assert_equal "streams", streams.turbo_streams_key
    turbo = Cabby::Config.new("CABBY_SECRET" => "app", "CABBY_STREAMS_SECRET" => "streams",
                              "CABBY_TURBO_STREAMS_SECRET" => "turbo")

    assert_equal "streams", turbo.streams_key
    assert_equal "turbo", turbo.turbo_streams_key
  end

  # As on the server: "none" turns a key off, with no fallback to the next one.
  def test_a_stream_key_of_none_is_off
    streams_off = Cabby::Config.new("CABBY_SECRET" => "app", "CABBY_STREAMS_SECRET" => "none")

    assert_nil streams_off.streams_key
    assert_nil streams_off.turbo_streams_key, "nothing left for Turbo to fall back to"
    turbo_off = Cabby::Config.new("CABBY_SECRET" => "app", "CABBY_TURBO_STREAMS_SECRET" => "none")

    assert_equal "app", turbo_off.streams_key
    assert_nil turbo_off.turbo_streams_key
    own_turbo_key = Cabby::Config.new("CABBY_SECRET" => "app", "CABBY_STREAMS_SECRET" => "none",
                                      "CABBY_TURBO_STREAMS_SECRET" => "turbo")

    assert_equal "turbo", own_turbo_key.turbo_streams_key
    assigned = Cabby::Config.new("CABBY_SECRET" => "app")
    assigned.turbo_streams_secret = "none"

    assert_nil assigned.turbo_streams_key
  end

  # What the Puma plugin gives the server it starts: keys from the file (the credentials) reach
  # the server as the variables it reads, "none" included; other settings stay out.
  def test_the_keys_for_the_server_environment
    config = config_with(<<~YAML, "development", "CABBY_JWT_SECRET" => "from-the-env", "CABBY_URL" => "ws://x")
      development:
        secret: from-the-credentials
        turbo_streams_secret: none
        streams_secret: " "
        broadcast_adapter: redis
    YAML
    config.broadcast_key = "assigned"

    assert_equal({ "CABBY_SECRET" => "from-the-credentials", "CABBY_BROADCAST_KEY" => "assigned",
                   "CABBY_TURBO_STREAMS_SECRET" => "none", "CABBY_JWT_SECRET" => "from-the-env" },
                 config.server_env)
    assert_empty Cabby::Config.new({}).server_env
  end

  # A key the app has no value for while its variable is set (nil in code, or a blank variable):
  # the server gets the variable empty, which it reads as no key, rather than unset, which
  # would let it read another variable for the same setting.
  def test_a_key_the_app_has_no_value_for_is_empty_in_the_server_environment
    config = Cabby::Config.new("CABBY_SECRET" => "from-the-env", "CABBY_JWT_SECRET" => "jwt",
                               "CABBY_STREAMS_SECRET" => " ")
    config.secret = nil
    config.jwt_secret = " "

    assert_equal({ "CABBY_SECRET" => "", "CABBY_JWT_SECRET" => "", "CABBY_STREAMS_SECRET" => "" }, config.server_env)
  end

  def test_the_dummy_app_loaded_its_file_at_boot
    assert_equal "dummy-turbo-key", BOOT_CABBY_CONFIG.turbo_streams_secret
  end

  private

  def config_with(yaml, environment, env = {})
    Dir.mktmpdir do |dir|
      path = File.join(dir, "cabby.yml")
      File.write(path, yaml)
      Cabby::Config.new(env).tap { |config| config.load_file(path, environment) }
    end
  end

  def sample(kind)
    case kind
    when :float then 1.5
    when :integer then 1234
    when :boolean then false
    when :adapter then "nats"
    else "value-#{kind}"
    end
  end
end
