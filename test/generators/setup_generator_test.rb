require "test_helper"
require "tmpdir"
require "shellwords"
require "rails/generators/test_case"
require "generators/cabby/setup/setup_generator"
require "support/cabby_server"

class SetupGeneratorTest < Rails::Generators::TestCase
  tests Cabby::Generators::SetupGenerator
  destination Dir.mktmpdir("cabby-generator")
  Minitest.after_run { FileUtils.rm_rf(destination_root) }

  ROUTES = <<~RUBY.freeze
    Rails.application.routes.draw do
      # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html
      get "up" => "rails/health#show", as: :rails_health_check
    end
  RUBY

  # What `rails new` writes in Rails 8.1.
  CABLE = <<~YAML.freeze
    # Async adapter only works within the same process, so for manually triggering cable updates from a console,
    # and seeing results in the browser, you must do so from the web console running inside the dev process,
    # not a terminal started via bin/rails console! Add "console" to any action or any ERB template view
    # to make the web console appear.
    development:
      adapter: async

    test:
      adapter: test

    production:
      adapter: solid_cable
      connects_to:
        database:
          writing: cable
      polling_interval: 0.1.seconds
      message_retention: 1.day
  YAML

  # What `rails new` writes in Rails 8.1, from its Solid Queue lines on.
  PUMA = <<~RUBY.freeze
    port ENV.fetch("PORT", 3000)

    # Allow puma to be restarted by `bin/rails restart` command.
    plugin :tmp_restart

    # Run the Solid Queue supervisor inside of Puma for single-server deployments.
    plugin :solid_queue if ENV["SOLID_QUEUE_IN_PUMA"]

    # Specify the PID file. Defaults to tmp/pids/server.pid in development.
    pidfile ENV["PIDFILE"] if ENV["PIDFILE"]
  RUBY

  # The server as this app needs it in development (the dummy app has Turbo); it reads its keys
  # from the environment.
  COMMAND = "bin/cabby --rpc_host=http://localhost:3000/_cabby --broadcast_adapter=http --turbo_streams " \
            "--port=8080".freeze
  # Values for the variables the app and the server read their keys from.
  KEYS = { "CABBY_SECRET" => "the-secret", "CABBY_TURBO_STREAMS_SECRET" => "the-turbo-key" }.freeze

  setup do
    prepare_destination
    FileUtils.mkdir_p(File.join(destination_root, "config"))
  end

  test "a fresh app" do
    write("config/routes.rb", ROUTES)
    write("config/cable.yml", CABLE)

    output = run_generator

    assert_file "config/cabby.yml"
    assert_file "config/routes.rb", %r{routes\.draw do\n  mount Cabby::Rails::RPC => "/_cabby"\n}
    assert_file "config/cable.yml" do |cable|
      assert_equal "cabby", adapters(cable)["development"]
      assert_equal "cabby", adapters(cable)["production"]
      assert_equal "test", adapters(cable)["test"]
      assert_includes cable, "# Async adapter only works within the same process"
      assert_includes cable, "polling_interval: 0.1.seconds"
    end
    assert_match(%r{update\s+config/cable.yml}, output)
    assert_includes output, "cabby --rpc_host=http://localhost:3000/_cabby --broadcast_adapter=http"
    refute_match(/--\w*secret/, output)
    assert_includes output, "export CABBY_SECRET=$(bin/rails secret)"
    assert_includes output, "export CABBY_TURBO_STREAMS_SECRET=$(bin/rails secret)"
    assert_includes output, "cabby: { secret: ..., turbo_streams_secret: ... }"
    assert_includes output, "Turbo Streams on the browser client @cabby/web"
    assert_includes output, "bin/rails g cabby:client"
  end

  test "the generated config/cabby.yml holds no secret and loads in every environment" do
    write("config/routes.rb", ROUTES)
    write("config/cable.yml", CABLE)
    run_generator

    assert_file "config/cabby.yml" do |yaml|
      refute_match(/secret:\s*["']?\w{16,}/, yaml)
      assert_match(/ENV/, yaml)
      assert_includes yaml, %(turbo_streams_secret: <%= ENV.fetch("CABBY_TURBO_STREAMS_SECRET"))
    end
    %w[development test production].each do |env|
      config = Cabby::Config.new({}).load_file(File.join(destination_root, "config/cabby.yml"), env)

      assert_equal "http", config.broadcast_adapter, env
    end
  end

  test "running it twice changes nothing the second time" do
    write("config/routes.rb", ROUTES)
    write("config/cable.yml", CABLE)
    run_generator
    before = snapshot

    run_generator

    assert_equal before, snapshot
    assert_equal 1, File.read(File.join(destination_root, "config/routes.rb")).scan("Cabby::Rails::RPC").size
  end

  test "a cable.yml with comments and an anchor" do
    write("config/routes.rb", ROUTES)
    write("config/cable.yml", <<~YAML)
      # Shared settings
      default: &default
        adapter: redis
        url: <%= ENV.fetch("REDIS_URL") { "redis://localhost:6379/1" } %>

      development:
        <<: *default # from above
        channel_prefix: app_development

      test:
        adapter: test

      production:
        <<: *default
        channel_prefix: app_production
    YAML

    run_generator

    assert_file "config/cable.yml" do |cable|
      assert_equal({ "development" => "cabby", "test" => "test", "production" => "cabby" },
                   adapters(cable).slice("development", "test", "production"))
      assert_equal "redis", adapters(cable)["default"], "the shared block is left alone"
      assert_includes cable, "# Shared settings"
      assert_includes cable, "<<: *default # from above"
      assert_includes cable, "channel_prefix: app_production"
    end
  end

  test "the previous adapter's settings are commented out, with a note" do
    write("config/routes.rb", ROUTES)
    write("config/cable.yml", <<~YAML)
      development:
        adapter: async

      test:
        adapter: test

      production:
        adapter: redis
        url: <%= ENV.fetch("REDIS_URL") { "redis://localhost:6379/1" } %>
        channel_prefix: app_production
    YAML

    run_generator

    assert_file "config/cable.yml" do |cable|
      assert_equal <<~YAML, cable
        development:
          adapter: cabby

        test:
          adapter: test

        production:
          adapter: cabby
          # The previous adapter's settings, not used by adapter: cabby:
          # url: <%= ENV.fetch("REDIS_URL") { "redis://localhost:6379/1" } %>
          # channel_prefix: app_production
      YAML
      assert_equal({ "adapter" => "cabby" }, YAML.safe_load(cable)["production"])
    end

    before = snapshot
    run_generator
    assert_equal before, snapshot, "running it again changes nothing"
  end

  test "nested settings of the previous adapter are commented out whole" do
    write("config/routes.rb", ROUTES)
    write("config/cable.yml", CABLE)

    run_generator

    assert_file "config/cable.yml" do |cable|
      assert_equal({ "adapter" => "cabby" }, YAML.safe_load(cable)["production"])
      assert_includes cable, <<~YAML.gsub(/^/, "  ")
        adapter: cabby
        # The previous adapter's settings, not used by adapter: cabby:
        # connects_to:
        #   database:
        #     writing: cable
        # polling_interval: 0.1.seconds
        # message_retention: 1.day
      YAML
      assert_equal({ "adapter" => "cabby" }, YAML.safe_load(cable)["development"])
    end
  end

  test "a section that already uses adapter: cabby keeps its other keys" do
    write("config/routes.rb", ROUTES)
    original = "development:\n  adapter: cabby\n  custom: kept\n\n" \
               "test:\n  adapter: test\n\nproduction:\n  adapter: cabby\n"
    write("config/cable.yml", original)

    run_generator

    assert_file "config/cable.yml", original
  end

  test "an app without cable.yml gets one" do
    write("config/routes.rb", ROUTES)

    run_generator

    assert_file "config/cable.yml" do |cable|
      assert_equal({ "development" => "cabby", "test" => "test", "production" => "cabby" }, adapters(cable))
    end
  end

  test "an unexpected cable.yml is left alone, with what to change" do
    write("config/routes.rb", ROUTES)
    write("config/cable.yml", "development: { adapter: async }\ntest:\n  adapter: test\n")

    output = run_generator

    assert_file "config/cable.yml", "development: { adapter: async }\ntest:\n  adapter: test\n"
    assert_match(%r{set `adapter: cabby` for development and production in config/cable.yml}, output)
  end

  test "an app with an import map gets the browser client pinned, once" do
    write("config/importmap.rb", %(pin "application"\n))

    run_generator
    output = run_generator

    assert_file "config/importmap.rb", %(pin "application"\npin "@cabby/web", to: "cabby-web.min.js"\n)
    assert_match(%r{identical\s+config/importmap.rb}, output)
  end

  test "a pin of @cabby/web the app already has is kept" do
    own = %(pin "@cabby/web", to: "https://example.com/cabby-web.js"\n)
    write("config/importmap.rb", own)

    run_generator

    assert_file "config/importmap.rb", own
  end

  test "an app without an import map gets no pin and the line for bundlers" do
    output = run_generator

    assert_no_file "config/importmap.rb"
    assert_includes output, "npm install github:cabbyhq/cabby-web"
  end

  test "--development=bin adds the server to Procfile.dev and installs bin/cabby" do
    write("Procfile.dev", "web: bin/rails server\njs: yarn build --watch") # no final newline
    write(".gitignore", "/log/*")

    output = run_generator %w[--development=bin]

    assert_file "Procfile.dev", "web: bin/rails server\njs: yarn build --watch\ncabby: #{COMMAND}\n"
    assert_file ".gitignore", "/log/*\n/bin/dist/\n"
    assert_file "bin/cabby", File.read(File.join(Cabby::Generators::SetupGenerator.source_root, "bin/cabby"))
    assert File.executable?(File.join(destination_root, "bin/cabby"))
    assert_includes output, "bin/dev"
  end

  test "--development=bin creates Procfile.dev with the app and the server" do
    output = run_generator %w[--development=bin]

    assert_file "Procfile.dev", "web: bin/rails server\ncabby: #{COMMAND}\n"
    assert_file ".gitignore", "/bin/dist/\n"
    assert_includes output, "foreman start -f Procfile.dev", "there is no bin/dev that runs Procfile.dev"
  end

  test "--development=bin twice changes nothing the second time" do
    write("Procfile.dev", "web: bin/rails server\n")
    write(".gitignore", "/bin/dist\n")
    run_generator %w[--development=bin]
    before = snapshot

    run_generator %w[--development=bin]

    assert_equal before, snapshot
    assert_file ".gitignore", "/bin/dist\n"
  end

  test "a Procfile.dev that already runs cabby is left as it is" do
    write("Procfile.dev", "web: bin/rails server\nws: cabby --port=8080\n")

    run_generator %w[--development=bin]

    assert_file "Procfile.dev", "web: bin/rails server\nws: cabby --port=8080\n"
  end

  test "--development=puma adds the plugin before Solid Queue's" do
    write("config/puma.rb", PUMA)

    output = run_generator %w[--development=puma]

    assert_file "config/puma.rb" do |puma|
      assert_includes puma, <<~RUBY
        plugin :tmp_restart

        # Run the Cabby server with Puma in development: CABBY_IN_PUMA=1 bin/rails server
        if ENV["CABBY_IN_PUMA"]
          plugin :cabby
          cabby_command "#{COMMAND}"
        end

        # Run the Solid Queue supervisor inside of Puma for single-server deployments.
        plugin :solid_queue if ENV["SOLID_QUEUE_IN_PUMA"]
      RUBY
    end
    assert_file "bin/cabby"
    assert_file ".gitignore", "/bin/dist/\n"
    assert_includes output, "CABBY_IN_PUMA=1 bin/rails server"

    before = snapshot
    run_generator %w[--development=puma]
    assert_equal before, snapshot, "running it again changes nothing"
  end

  test "--development=puma appends the plugin to a config/puma.rb without Solid Queue" do
    write("config/puma.rb", "threads 3, 3") # no final newline

    run_generator %w[--development=puma]

    assert_file "config/puma.rb", /\Athreads 3, 3\n\n# Run the Cabby server.*\n  plugin :cabby\n.*\nend\n\z/m
  end

  test "--development=puma without config/puma.rb says what to add" do
    output = run_generator %w[--development=puma]

    assert_no_file "config/puma.rb"
    assert_includes output, %(plugin :cabby)
    assert_includes output, %(cabby_command "#{COMMAND}")
  end

  test "--development=docker prints a Docker Compose snippet and writes no server files" do
    output = run_generator %w[--development=docker]

    snippet = output[/^services:\n.*?(?=\n\S|\z)/m]
    compose = YAML.safe_load(snippet)
    cabby = compose.dig("services", "cabby")

    assert_equal "ghcr.io/cabbyhq/cabby:#{Cabby::Rails::SERVER_VERSION}", cabby["image"]
    assert_equal ["8080:8080"], cabby["ports"]
    assert_equal({ "CABBY_RPC_HOST" => "http://web:3000/_cabby", "CABBY_SECRET" => "$CABBY_SECRET",
                   "CABBY_BROADCAST_ADAPTER" => "http", "CABBY_TURBO_STREAMS" => "true",
                   "CABBY_TURBO_STREAMS_SECRET" => "$CABBY_TURBO_STREAMS_SECRET",
                   "CABBY_HTTP_BROADCAST_PORT" => 8090 }, cabby["environment"])
    assert_equal({ "CABBY_SECRET" => "$CABBY_SECRET", "CABBY_TURBO_STREAMS_SECRET" => "$CABBY_TURBO_STREAMS_SECRET",
                   "CABBY_BROADCAST_URL" => "http://cabby:8090/_broadcast", "RAILS_DEVELOPMENT_HOSTS" => "web" },
                 compose.dig("services", "web", "environment"))
    assert_no_file "bin/cabby"
    assert_no_file "Procfile.dev"
    assert_no_file ".gitignore"
  end

  test "--development=skip writes no server files and prints the command" do
    output = run_generator %w[--development=skip]

    assert_no_file "bin/cabby"
    assert_no_file "Procfile.dev"
    assert_includes output, COMMAND.delete_prefix("bin/")
  end

  test "another --development value is refused" do
    err = capture(:stderr) { run_generator %w[--development=foreman] }

    assert_match(/Expected '--development' to be one of bin, puma, docker, skip/, err)
  end

  test "without --development, an app with Procfile.dev gets the Procfile line" do
    write("Procfile.dev", "web: bin/rails server\n")
    write("config/puma.rb", PUMA)

    run_generator

    assert_file "Procfile.dev", %r{^cabby: bin/cabby }
    assert_file "config/puma.rb", PUMA
  end

  test "without --development, an app with config/puma.rb only gets the Puma plugin" do
    write("config/puma.rb", PUMA)

    run_generator

    assert_no_file "Procfile.dev"
    assert_file "config/puma.rb", /plugin :cabby/
  end

  test "without --development, an app with neither gets the command to run" do
    output = run_generator

    assert_no_file "bin/cabby"
    assert_includes output, COMMAND.delete_prefix("bin/")
  end

  test "on a terminal it asks, offering the default the app suggests" do
    write("config/puma.rb", PUMA)
    asked = nil
    generator.define_singleton_method(:interactive?) { true }
    generator.define_singleton_method(:ask) do |question, **options|
      asked = [question, options]
      "docker"
    end

    output = capture(:stdout) { generator.invoke_all }

    assert_equal ["How should Cabby run in development?", { limited_to: %w[bin puma docker skip], default: "puma" }],
                 asked
    assert_includes output, "ghcr.io/cabbyhq/cabby"
    assert_file "config/puma.rb", PUMA
  end

  # The app signs with exactly the keys the server verifies with, whichever way the server runs,
  # and its Turbo Streams key is not the secret, the $pubsub key. No command line holds a key:
  # the server reads them from the same variables as the app.
  test "config/cabby.yml and every server setup take the keys from the same variables" do
    write("config/puma.rb", PUMA)
    docker = run_generator %w[--development=docker]
    run_generator %w[--development=bin]
    run_generator %w[--development=puma]
    skip_output = run_generator %w[--development=skip]
    app = app_config(KEYS)
    compose = YAML.safe_load(docker[/^services:\n.*?(?=\n\S|\z)/m]).fetch("services")

    assert_equal KEYS.values, [app.secret, app.turbo_streams_key]
    { "Procfile.dev" => File.read(File.join(destination_root, "Procfile.dev"))[/^cabby: (.*)$/, 1],
      "config/puma.rb" => File.read(File.join(destination_root, "config/puma.rb"))[/cabby_command "(.*)"/, 1],
      "the printed command" => skip_output[/^\s*(cabby --rpc_host=.*)$/, 1] }.each do |where, command|
      assert_includes command, "--rpc_host=", where
      refute_match(/secret|\$/, command, where)
    end
    in_compose = compose.transform_values { |service| service["environment"].transform_values { |v| expand(v, KEYS) } }
    cabby = in_compose.fetch("cabby")

    assert_equal [app_config(in_compose.fetch("web")).secret, app_config(in_compose.fetch("web")).turbo_streams_key],
                 cabby.values_at("CABBY_SECRET", "CABBY_TURBO_STREAMS_SECRET"), "Docker Compose"
  end

  # Only the Puma plugin gives the server keys the app keeps in its credentials.
  test "the credentials hint says whether the server gets the keys from them" do
    write("config/puma.rb", PUMA)
    given = "config/cabby.yml reads either, and plugin :cabby gives them to the server"
    not_given = "but the server reads them from its environment only"

    assert_includes run_generator(%w[--development=puma]), given
    %w[bin docker skip].each do |development|
      output = run_generator(["--development=#{development}"])

      assert_includes output, not_given, development
      refute_includes output, given, development
    end
  end

  test "an app without Turbo shares the secret alone" do
    generator([], { "development" => "bin" }).define_singleton_method(:turbo_loaded?) { false }

    output = capture(:stdout) { generator.invoke_all }

    assert_file "Procfile.dev", "web: bin/rails server\ncabby: bin/cabby --rpc_host=http://localhost:3000/_cabby " \
                                "--broadcast_adapter=http --port=8080\n"
    assert_file("config/cabby.yml") { |yaml| refute_includes yaml, "turbo_streams_secret" }
    assert_includes output, "export CABBY_SECRET=$(bin/rails secret)"
    assert_includes output, "cabby: { secret: ... }"
    refute_includes output, "CABBY_TURBO_STREAMS_SECRET"
  end

  test "the server starts with the generated command without the shared key warning" do
    skip CabbyServer.skip_message unless CabbyServer.bin
    run_generator %w[--development=bin]
    command = File.read(File.join(destination_root, "Procfile.dev"))[/^cabby: (.*)$/, 1]
    flags = Shellwords.split(command).drop(1).grep_v(/\A--port=/)
    warning = "signed names are also accepted by"

    generated = CabbyServer.new(*flags, env: KEYS).start
    shared = CabbyServer.new(*flags, env: KEYS.slice("CABBY_SECRET")).start

    refute_includes generated.log_text, warning
    assert_includes shared.log_text, warning, "the warning of one key for both"
  ensure
    [generated, shared].compact.each(&:stop)
  end

  test "an import map without a final newline gets the pin on a line of its own" do
    write("config/importmap.rb", %(pin "application"))

    run_generator

    assert_file "config/importmap.rb", %(pin "application"\npin "@cabby/web", to: "cabby-web.min.js"\n)
  end

  private

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(File.join(destination_root, path)))
    File.write(File.join(destination_root, path), content)
  end

  def snapshot
    Dir[File.join(destination_root, "**/*")].select { |f| File.file?(f) }.sort.to_h { |f| [f, File.read(f)] }
  end

  # The settings the generated config/cabby.yml gives, its ERB run with `env` (the file alone:
  # the gem would read CABBY_* variables over it).
  def app_config(env)
    previous = env.keys.index_with { |name| ENV.fetch(name, nil) }
    ENV.update(env)
    Cabby::Config.new({}).load_file(File.join(destination_root, "config/cabby.yml"), "development")
  ensure
    ENV.update(previous.compact)
    previous.select { |_, value| value.nil? }.each_key { |name| ENV.delete(name) }
  end

  # `text` with each $VARIABLE replaced by its value in `env`, as a shell or Docker Compose does.
  def expand(text, env) = text.to_s.gsub(/\$(\w+)/) { env.fetch(Regexp.last_match(1)) }

  def adapters(yaml)
    data = YAML.safe_load(yaml.gsub(/<%=.*?%>/, "x"), aliases: true)
    data.transform_values { |section| section.is_a?(Hash) ? section["adapter"] : nil }
  end
end
