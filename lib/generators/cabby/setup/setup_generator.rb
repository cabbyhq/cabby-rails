require "rails/generators"
require "yaml"
require "generators/cabby/helpers"

module Cabby
  module Generators
    # bin/rails g cabby:setup: config/cabby.yml, adapter: cabby, the /_cabby endpoint, the
    # browser client's import map pin, how the server runs in development (--development), and
    # the cabby command that matches. Running it again changes nothing.
    class SetupGenerator < ::Rails::Generators::Base
      include Helpers

      source_root File.expand_path("templates", __dir__)

      ENVIRONMENTS = %w[development production].freeze
      MOUNT = %(  mount Cabby::Rails::RPC => "/_cabby"\n).freeze
      PIN = Helpers.pin("@cabby/web").freeze

      DEVELOPMENT = %w[bin puma docker skip].freeze
      RPC_HOST = "http://localhost:3000/_cabby".freeze
      BINSTUB = "bin/cabby".freeze
      PUMA_START = "CABBY_IN_PUMA=1 bin/rails server".freeze
      GITIGNORE = "/bin/dist/\n".freeze
      OWN_GITIGNORE = %r{^/?bin/dist/?$}
      # The variables the app (config/cabby.yml) and the server read the same keys from, by setting.
      KEYS = { secret: "CABBY_SECRET", turbo_streams_secret: "CABBY_TURBO_STREAMS_SECRET" }.freeze
      # A Procfile process that runs the server.
      PROCFILE_SERVER = /^[\w-]+:.*\bcabby\b/
      PUMA_PLUGIN = /^\s*plugin\s+:cabby\b/
      # The Solid Queue plugin line with the comment above it.
      SOLID_QUEUE_PLUGIN = /^(?:[ \t]*#.*\n)*[ \t]*plugin[ \t]+:solid_queue\b/

      class_option :development, type: :string, enum: DEVELOPMENT,
                                 desc: "How the server runs in development: bin (a line in Procfile.dev), " \
                                       "puma (with Puma), docker (prints a Docker Compose snippet) or skip. " \
                                       "Default: from the app's Procfile.dev or config/puma.rb, asked on a terminal"

      def create_config
        template "cabby.yml.tt", "config/cabby.yml", skip: true
      end

      def use_the_cabby_adapter
        original = app_file("config/cable.yml")
        return copy_file("cable.yml", "config/cable.yml") unless original

        edited = CableYaml.new(original).with_adapter(ENVIRONMENTS)
        return @cable_instructions = true unless edited

        update_file "config/cable.yml", edited
      end

      def mount_the_endpoint
        routes = app_file("config/routes.rb")
        return @routes_instructions = true unless routes&.match?(/\.routes\.draw do/)
        return say_status(:identical, "config/routes.rb") if routes.include?("Cabby::Rails::RPC")

        inject_into_file "config/routes.rb", MOUNT, after: /\.routes\.draw do[^\n]*\n/
      end

      # Only for apps with an import map; one that pins @cabby/web itself keeps its pin.
      def pin_the_browser_client
        return @bundler_instructions = true unless app_file(IMPORTMAP)

        pin "@cabby/web"
      end

      def run_the_server_in_development
        case development
        when "bin" then add_to_procfile
        when "puma" then add_the_puma_plugin
        when "docker" then say "\nIn Docker Compose, add the server next to the app:\n\n#{compose_snippet}"
        end
      end

      def next_steps
        say ""
        if @cable_instructions
          say "config/cable.yml was left as it is: set `adapter: cabby` for development and production in " \
              "config/cable.yml.", :yellow
        end
        if @routes_instructions
          say "config/routes.rb was not changed: add `#{MOUNT.strip}` inside the routes block.", :yellow
        end
        if @bundler_instructions
          say "No config/importmap.rb: with a JavaScript bundler, install the browser client with " \
              "`#{bundler_install}`."
        end
        say <<~TEXT
          Next:

            1. #{keys_instructions.gsub("\n", "\n     ")}

            2. #{start_instructions.gsub("\n", "\n     ")}

            3. Browsers connect to ws://localhost:8080/cable (url in config/cabby.yml).

          #{client_suggestion}: bin/rails g cabby:client
        TEXT
      end

      private

      # --development, or the default this app suggests; asked only on a terminal, so a script
      # never waits for an answer.
      def development
        @development ||= options[:development] || (interactive? ? ask_development : default_development)
      end

      def ask_development
        ask("How should Cabby run in development?", limited_to: DEVELOPMENT, default: default_development)
      end

      def default_development
        if app_file("Procfile.dev") then "bin"
        elsif app_file("config/puma.rb") then "puma"
        else "skip"
        end
      end

      def interactive? = $stdin.tty? && $stdout.tty?

      # The secret, and with Turbo a key of its own for Turbo Streams names: with the secret's, a
      # Turbo Streams name would also be a $pubsub signed name, and the server warns at startup.
      def shared_keys = turbo_loaded? ? KEYS : KEYS.slice(:secret)

      def keys_instructions
        exports = shared_keys.values.map { |variable| "  export #{variable}=$(bin/rails secret)" }
        what, pronoun = shared_keys.one? ? %w[secret it] : %w[keys them]
        ["Give the app and the server the same #{what}, for example:", *exports, *credentials_hint(pronoun)].join("\n")
      end

      # The credentials reach the server only through the Puma plugin; elsewhere it reads its
      # environment alone.
      def credentials_hint(pronoun)
        credentials = "cabby: { #{shared_keys.keys.map { |key| "#{key}: ..." }.join(", ")} }"
        if development == "puma"
          ["(or put #{pronoun} in the credentials as #{credentials}:",
           "config/cabby.yml reads either, and plugin :cabby gives #{pronoun} to the server)."]
        else
          ["(config/cabby.yml also reads #{pronoun} from the credentials, #{credentials},",
           "but the server reads #{pronoun} from its environment only)."]
        end
      end

      def client_suggestion
        return "The browser client @cabby/web in a module of the app" unless turbo_loaded?

        "Turbo Streams on the browser client @cabby/web (one connection, missed messages applied after a " \
          "reconnect, to_others leaving out the page that made the request)"
      end

      def add_to_procfile
        install_the_binstub
        append_line "Procfile.dev", "cabby: #{cabby_command}\n",
                    present: PROCFILE_SERVER, initial: "web: bin/rails server\n"
      end

      def add_the_puma_plugin
        install_the_binstub
        puma = app_file("config/puma.rb")
        return @puma_instructions = true unless puma
        return say_status(:identical, "config/puma.rb") if puma.match?(PUMA_PLUGIN)

        # Before Solid Queue's plugin, as anything added to a Rails 8 config/puma.rb would be.
        if puma.match?(SOLID_QUEUE_PLUGIN)
          inject_into_file "config/puma.rb", "#{puma_plugin}\n", before: SOLID_QUEUE_PLUGIN
        else
          append_line "config/puma.rb", "\n#{puma_plugin}", present: PUMA_PLUGIN
        end
      end

      # bin/cabby installs the server in bin/dist, which stays out of the repository.
      def install_the_binstub
        copy_file BINSTUB, skip: true
        chmod BINSTUB, 0o755, verbose: false
        append_line ".gitignore", GITIGNORE, present: OWN_GITIGNORE
      end

      def puma_plugin
        <<~RUBY
          # Run the Cabby server with Puma in development: #{PUMA_START}
          if ENV["CABBY_IN_PUMA"]
            plugin :cabby
            cabby_command "#{cabby_command}"
          end
        RUBY
      end

      def start_instructions
        case development
        when "bin"
          if app_file("bin/dev")&.include?("Procfile.dev")
            return "bin/dev starts the server with the app (Procfile.dev)."
          end

          "Start the server with the app: foreman start -f Procfile.dev\n(bin/dev does not run Procfile.dev here)."
        when "puma"
          return "Start the app with the server: #{PUMA_START}" unless @puma_instructions

          "Add to config/puma.rb, then start the app with #{PUMA_START}:\n#{puma_plugin}"
        when "docker" then "Start the server with the app: docker compose up (the services above)."
        else "Start the server next to the app:\n  #{cabby_command}"
        end
      end

      # The server's settings this app needs in development, by flag name, its keys aside: the
      # server reads those from its environment (shared_keys). The server confirms Turbo Stream
      # subscriptions itself, with the key the gem gives Turbo.
      def server_settings(rpc_host)
        settings = { rpc_host: rpc_host, broadcast_adapter: "http" }
        turbo_loaded? ? settings.merge(turbo_streams: true) : settings
      end

      # On port 8080 whatever PORT says: bin/dev gives each process a PORT, and the server reads it.
      # Through bin/cabby where the generator wrote it.
      def cabby_command
        executable = %w[bin puma].include?(development) ? BINSTUB : "cabby"
        flags = server_settings(RPC_HOST).merge(port: 8080).map do |name, value|
          value == true ? "--#{name}" : "--#{name}=#{value}"
        end
        [executable, *flags].join(" ")
      end

      # The server's flags as its CABBY_* variables, with the keys the app gets too; broadcasts on
      # a port of their own, which the app reaches on the Compose network.
      def compose_snippet
        server = server_settings("http://web:3000/_cabby").merge(http_broadcast_port: 8090).map do |name, value|
          "CABBY_#{name.upcase}: #{value == true ? %("true") : value}"
        end
        <<~YAML
          services:
            web: # the app, on port 3000
              environment:
          #{compose_keys.join("\n")}
                CABBY_BROADCAST_URL: http://cabby:8090/_broadcast
                RAILS_DEVELOPMENT_HOSTS: web # the server calls the app as web:3000
            cabby:
              image: ghcr.io/cabbyhq/cabby:#{Cabby::Rails::SERVER_VERSION}
              ports:
                - "8080:8080" # ws://localhost:8080/cable
              environment:
          #{compose_keys.join("\n")}
          #{server.map { |line| "      #{line}" }.join("\n")}
        YAML
      end

      def compose_keys = shared_keys.values.map { |variable| "      #{variable}: $#{variable}" }

      # Sets `adapter: cabby` in some sections of a cable.yml, line by line so comments, anchors
      # and other sections stay, and comments out the replaced adapter's settings in those
      # sections. nil when the file has a shape this does not handle.
      class CableYaml
        NOTE = "# The previous adapter's settings, not used by adapter: cabby:".freeze

        def initialize(text)
          @text = text
        end

        def with_adapter(environments)
          lines = environments.inject(@text.lines) { |current, env| current && set_adapter(current, env) }
          edited = lines&.join
          edited if edited && adapters_ok?(edited, environments)
        end

        private

        def set_adapter(lines, env)
          start = lines.index { |line| line.match?(/\A#{env}:\s*(#.*)?\Z/) }
          return append_section(lines, env) if start.nil? && lines.none? { |line| line.start_with?("#{env}:") }

          start && set_in_section(lines.dup, start)
        end

        def set_in_section(lines, start)
          block = section_lines(lines, start)
          indent = block.lazy.map { |i| lines[i][/\A( +)\S/, 1] }.find(&:itself) || "  "
          adapter = block.find { |i| lines[i].match?(/\A#{indent}adapter:/) }
          # A section that already uses the adapter is left as it is, other keys included.
          return lines if adapter && lines[adapter].match?(/adapter:\s*cabby\s*(#.*)?\Z/)

          unless adapter
            # After a merge key, so the section's own adapter wins over the merged one.
            merge = block.select { |i| lines[i].match?(/\A#{indent}<<:/) }.last
            adapter = (merge || start) + 1
            lines.insert(adapter, "#{indent}adapter: cabby\n")
            block = section_lines(lines, start)
          end
          lines[block] = with_previous_settings_commented(lines, block, adapter, indent)
          lines
        end

        # The section's lines with `adapter: cabby` and the settings of the adapter it replaces
        # (url, channel_prefix, connects_to and what is nested in them, ...) commented out under
        # a note: the cabby adapter reads none of them. Merge keys, comments and blank lines stay.
        def with_previous_settings_commented(lines, block, adapter, indent)
          noted = false
          block.flat_map do |i|
            next ["#{indent}adapter: cabby\n"] if i == adapter
            next [lines[i]] unless previous_setting?(lines[i], indent)

            note = noted ? [] : ["#{indent}#{NOTE}\n"]
            noted = true
            note + [lines[i].sub(/\A#{indent}/, "#{indent}# ")]
          end
        end

        def previous_setting?(line, indent)
          line.start_with?(indent) && !line.strip.empty? && !line.lstrip.start_with?("#") &&
            !line.match?(/\A#{indent}<<:/)
        end

        # The indented (or blank) lines after a section's key.
        def section_lines(lines, start)
          finish = start + 1
          finish += 1 while finish < lines.size && lines[finish].match?(/\A(\s|\z)/)
          ((start + 1)...finish)
        end

        def append_section(lines, env)
          separator = lines.last.to_s.end_with?("\n\n") || lines.empty? ? "" : "\n"
          lines + ["#{separator}#{env}:\n", "  adapter: cabby\n"]
        end

        # The result must parse with the adapter set and the other sections as they were.
        def adapters_ok?(edited, environments)
          before = parse(@text)
          after = parse(edited)
          return false unless before.is_a?(Hash) && after.is_a?(Hash)

          environments.all? { |env| after.dig(env, "adapter") == "cabby" } &&
            (before.keys - environments).all? { |key| before[key] == after[key] }
        rescue Psych::Exception
          false
        end

        def parse(text) = YAML.safe_load(text.gsub(/<%.*?%>/m, "erb"), aliases: true)
      end
    end
  end
end
