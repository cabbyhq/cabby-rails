require "cabby/rails/browser_client"

module Cabby
  module Generators
    # What the generators share: reading and changing the app's files, the import map pins, and
    # whether the app has Turbo.
    module Helpers
      IMPORTMAP = "config/importmap.rb".freeze

      # The line of config/importmap.rb that pins `name`: to the file of the browser client the gem
      # carries by that name, else to the app's own module (app/javascript/<name>.js).
      def self.pin(name, to = Cabby::Rails::BrowserClient::FILES[name]) = %(pin "#{name}"#{%(, to: "#{to}") if to}\n)

      private

      def app_file(path)
        full = File.join(destination_root, path)
        File.read(full) if File.exist?(full)
      end

      # Adds `line` at the end of `path` unless the file matches `present`. A missing file is
      # created, with `initial` first.
      def append_line(path, line, present:, initial: "")
        text = app_file(path)
        return say_status(:identical, path) if text&.match?(present)
        return create_file(path, initial + line) unless text

        append_to_file path, on_its_own_line(text, line)
      end

      # `line`, after the newline `text` may lack at its end.
      def on_its_own_line(text, line) = text.empty? || text.end_with?("\n") ? line : "\n#{line}"

      # Writes `edited` over `path`, or reports the file identical.
      def update_file(path, edited)
        return say_status(:identical, path) if edited == app_file(path)

        File.write(File.join(destination_root, path), edited) unless options[:pretend]
        say_status :update, path
      end

      # Pins `name` in config/importmap.rb; a pin of that name the app already has is kept.
      def pin(name)
        append_line IMPORTMAP, Helpers.pin(name), present: /^\s*pin\s+["']#{Regexp.escape(name)}["']/
      end

      def bundler_install = "npm install github:cabbyhq/cabby-web#v#{Cabby::Rails::BrowserClient.version}"

      def turbo_loaded? = !defined?(::Turbo).nil?
    end
  end
end
