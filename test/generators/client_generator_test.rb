require "test_helper"
require "tmpdir"
require "rails/generators/test_case"
require "generators/cabby/client/client_generator"

class ClientGeneratorTest < Rails::Generators::TestCase
  tests Cabby::Generators::ClientGenerator
  destination Dir.mktmpdir("cabby-client-generator")
  Minitest.after_run { FileUtils.rm_rf(destination_root) }

  # What `rails new` writes in Rails 8.1.
  APPLICATION = <<~JS.freeze
    // Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
    import "@hotwired/turbo-rails"
    import "controllers"
  JS
  IMPORTMAP = <<~RUBY.freeze
    # Pin npm packages by running ./bin/importmap

    pin "application"
    pin "@hotwired/turbo-rails", to: "turbo.min.js"
    pin "@hotwired/stimulus", to: "stimulus.min.js"
    pin "@hotwired/stimulus-loading", to: "stimulus-loading.js"
    pin_all_from "app/javascript/controllers", under: "controllers"
  RUBY
  TURBO_IMPORT = %(import "@hotwired/turbo-rails"\n).freeze
  # What the generator adds after cabby:setup's pin, with Turbo.
  PINS = %(pin "@cabby/web/turbo", to: "cabby-web-turbo.min.js"\npin "cabby"\n).freeze
  # What cabby:setup has added.
  SETUP_PIN = %(pin "@cabby/web", to: "cabby-web.min.js"\n).freeze
  LAYOUT = "app/views/layouts/application.html.erb".freeze
  URL_HINT = Cabby::Generators::ClientGenerator::URL_HINT

  # The module for an app with Turbo and action_cable_meta_tag (the dummy app has Turbo).
  MODULE = <<~JS.freeze
    // The app's Cabby client (@cabby/web), on the WebSocket URL the layout renders.
    // application.js imports this module before @hotwired/turbo-rails, so turbo_stream_from's
    // elements subscribe on this client: one connection, missed Turbo Stream actions applied after a
    // reconnect, and its session id sent with Turbo's requests (X-Socket-ID) for to_others: true.
    import { createClient } from "@cabby/web"
    import { startTurboStreams } from "@cabby/web/turbo"

    const url = document.querySelector('meta[name="action-cable-url"]')?.content ?? "/cable"

    export const cabby = createClient(url)

    startTurboStreams(cabby)
  JS

  setup do
    prepare_destination
    write("config/importmap.rb", IMPORTMAP + SETUP_PIN)
    write("app/javascript/application.js", APPLICATION)
    write(LAYOUT, "<head>\n  <%= action_cable_meta_tag %>\n</head>\n")
  end

  test "an app with Turbo: the module, imported before turbo-rails, and the pins" do
    output = run_generator

    assert_file "app/javascript/cabby.js", MODULE
    assert_file "app/javascript/application.js", APPLICATION.sub(TURBO_IMPORT, %(import "cabby"\n#{TURBO_IMPORT}))
    assert_file "config/importmap.rb", IMPORTMAP + SETUP_PIN + PINS
    assert_match(%r{identical\s+config/importmap.rb}, output, "the @cabby/web pin cabby:setup wrote is kept")
    assert_match(%r{update\s+app/javascript/application.js}, output)
    assert_includes output, Cabby::Generators::ClientGenerator::SINCE_STEP
  end

  test "running it twice changes nothing the second time" do
    run_generator
    before = snapshot

    output = run_generator

    assert_equal before, snapshot
    %w[config/importmap.rb app/javascript/cabby.js app/javascript/application.js].each do |path|
      assert_match(/identical\s+#{Regexp.escape(path)}/, output)
    end
  end

  test "the pins of an app that has not run cabby:setup" do
    write("config/importmap.rb", IMPORTMAP.chomp) # no final newline

    run_generator

    assert_file "config/importmap.rb", IMPORTMAP + SETUP_PIN + PINS
  end

  test "a module written by cabby-rails 0.4.0 is the one it writes now" do
    write("app/javascript/cabby.js", MODULE)
    write("app/javascript/application.js", %(import "cabby"\n#{TURBO_IMPORT}))

    output = run_generator

    assert_match(%r{identical\s+app/javascript/cabby.js}, output)
    refute_includes output, "Nothing was changed"
  end

  test "an app without Turbo gets the client alone, imported first" do
    write("app/javascript/application.js", %(import "controllers"\n))

    run_generator %w[--skip-turbo]

    assert_file "app/javascript/cabby.js" do |js|
      assert_equal <<~JS, js
        // The app's Cabby client (@cabby/web), on the WebSocket URL the layout renders.
        import { createClient } from "@cabby/web"

        const url = document.querySelector('meta[name="action-cable-url"]')?.content ?? "/cable"

        export const cabby = createClient(url)
      JS
    end
    assert_file "app/javascript/application.js", %(import "cabby"\nimport "controllers"\n)
    assert_file "config/importmap.rb", "#{IMPORTMAP}#{SETUP_PIN}pin \"cabby\"\n"
  end

  test "an application.js without imports gets the import at its end" do
    write("app/javascript/application.js", "// nothing yet") # no final newline

    run_generator %w[--skip-turbo]

    assert_file "app/javascript/application.js", %(// nothing yet\nimport "cabby"\n)
  end

  test "a layout with action_cable_with_jwt_meta_tag: a new token from the page" do
    write(LAYOUT, "<%= action_cable_with_jwt_meta_tag(current_user: current_user) %>\n")

    run_generator

    assert_file "app/javascript/cabby.js" do |js|
      assert_includes js, %(import { createClient, tokenFromPage } from "@cabby/web"\n)
      assert_includes js, "// When the token expires, a new one from the page, loaded again in the background.\n" \
                          "export const cabby = createClient(url, { refreshToken: tokenFromPage() })\n"
      refute_includes js, "cabby-token"
    end
  end

  test "a layout with cabby_token_meta_tag: the token from its meta tag, and a new one from the page" do
    write(LAYOUT, "<%= action_cable_meta_tag %>\n<%= cabby_token_meta_tag(current_user: current_user) %>\n")

    run_generator

    assert_file "app/javascript/cabby.js" do |js|
      assert_includes js, %(const token = document.querySelector('meta[name="cabby-token"]')?.content\n)
      assert_includes js, "export const cabby = createClient(url, { token, refreshToken: tokenFromPage() })\n"
    end
  end

  test "the names the module imports are exports of the files the gem carries" do
    write(LAYOUT, "<%= cabby_token_meta_tag(current_user: current_user) %>\n")
    run_generator

    imports = File.read(File.join(destination_root, "app/javascript/cabby.js"))
                  .scan(/^import \{ ([^}]+) \} from "([^"]+)"$/)

    assert_equal ["@cabby/web", "@cabby/web/turbo"], imports.map(&:last)
    imports.each do |names, from|
      file = File.join(Cabby::Rails::BrowserClient::DIR, Cabby::Rails::BrowserClient::FILES.fetch(from))
      exported = File.read(file)[/export\{([^}]*)\};?\s*\z/, 1].to_s.split(",").map { |e| e.split(" as ").last }

      assert_empty names.split(", ") - exported, "not exported by #{file}"
    end
  end

  test "the README shows the module and the install command as the generator writes them" do
    readme = File.read(File.expand_path("../../README.md", __dir__))
    version = Cabby::Rails::BrowserClient.version

    assert_includes readme, MODULE
    assert_equal ["v#{version}"], readme.scan(%r{github:cabbyhq/cabby-web#(\S+?)`}).flatten.uniq
    assert_includes readme, %(`bundle exec rake "client:vendor[../cabby-web,#{version}]"`)
    pins = readme.scan(%r{pin "(@cabby/web(?:/[\w-]+)?)", to: "([^"]+)"})
    refute_empty pins
    pins.each { |name, file| assert_equal Cabby::Rails::BrowserClient::FILES.fetch(name), file }

    imports = readme.scan(%r{^import \{ ([^\}]+) \} from "(@cabby/web(?:/[\w-]+)?)"$})
    refute_empty imports
    imports.each do |names, from|
      file = File.join(Cabby::Rails::BrowserClient::DIR, Cabby::Rails::BrowserClient::FILES.fetch(from))
      exported = File.read(file)[/export\{([^}]*)\};?\s*\z/, 1].to_s.split(",").map { |e| e.split(" as ").last }

      assert_empty names.split(", ") - exported, "not exported by #{file}"
    end
  end

  test "without application.js nothing changes, and it says what to do" do
    FileUtils.rm(File.join(destination_root, "app/javascript/application.js"))

    assert_refused "There is no app/javascript/application.js."
  end

  test "a cabby.js with other content is kept, and nothing changes" do
    write("app/javascript/cabby.js", "export const mine = 1\n")

    assert_refused "app/javascript/cabby.js exists with other content."
  end

  test "an application.js that does not import turbo-rails is left alone" do
    write("app/javascript/application.js", %(import "controllers"\n))

    assert_refused "app/javascript/application.js does not import @hotwired/turbo-rails."
  end

  test "an application.js with imports before turbo-rails gets the module before all of them" do
    others = %(import "./polyfills"\nimport { a,\n  b } from "lib"\n)
    write("app/javascript/application.js", "// first\n#{others}#{TURBO_IMPORT}")

    output = run_generator

    assert_file "app/javascript/application.js", %(// first\nimport "cabby"\n#{others}#{TURBO_IMPORT})
    assert_file "app/javascript/cabby.js", MODULE
    refute_includes output, "Nothing was changed"
  end

  test "no hint when a layout renders the URL's meta tag" do
    output = run_generator

    refute_includes output, URL_HINT
  end

  test "a hint when no layout or helper renders the URL's meta tag; the files are written" do
    write(LAYOUT, "<head>\n  <%= csrf_meta_tags %>\n</head>\n")

    output = run_generator

    assert_includes output, URL_HINT
    assert_file "app/javascript/cabby.js", MODULE
    assert_file "app/javascript/application.js", APPLICATION.sub(TURBO_IMPORT, %(import "cabby"\n#{TURBO_IMPORT}))
  end

  test "no hint when a helper renders the URL's meta tag" do
    write(LAYOUT, "<head>\n  <%= cable_tags %>\n</head>\n")
    write("app/helpers/application_helper.rb", %(def cable_tags = tag.meta(name: "action-cable-url", content: url)\n))

    output = run_generator

    refute_includes output, URL_HINT
  end

  test "an application.js that imports the module after another is left alone" do
    write("app/javascript/application.js", %(#{APPLICATION}import "cabby"\n))

    assert_refused %(app/javascript/application.js imports "cabby", but not first.)
  end

  test "an app with a JavaScript bundler gets the install command and the steps, and no file" do
    FileUtils.rm(File.join(destination_root, "config/importmap.rb"))
    before = snapshot

    output = run_generator

    assert_equal before, snapshot
    assert_includes output, "npm install github:cabbyhq/cabby-web#v#{Cabby::Rails::BrowserClient.version}"
    assert_includes output, indented(MODULE)
    assert_includes output, "app/javascript/application.js, as its first import (before @hotwired/turbo-rails):\n\n" \
                            "#{indented(%(import "./cabby"\n))}"
    refute_includes output, "pin "
  end

  private

  # The app as it was, and every step to take by hand.
  def assert_refused(reason)
    before = snapshot

    output = run_generator

    assert_equal before, snapshot, "nothing changed"
    assert_includes output, "#{reason} Nothing was changed. To set the client up by hand:"
    assert_includes output, indented(SETUP_PIN + PINS)
    assert_includes output, indented(MODULE)
    assert_includes output, indented(%(import "cabby"\n))
  end

  def indented(text) = text.gsub(/^(?=.)/, "       ")

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(File.join(destination_root, path)))
    File.write(File.join(destination_root, path), content)
  end

  def snapshot
    Dir[File.join(destination_root, "**/*")].select { |f| File.file?(f) }.sort.to_h { |f| [f, File.read(f)] }
  end
end
