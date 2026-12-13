require "test_helper"
require "open3"
require "rails/generators"
require "generators/cabby/setup/setup_generator"
require "generators/cabby/client/client_generator"
require "cabby/rails/rubocop"
require "puma/dsl" # Puma's settings, which the skill names (preload_app!)
require "puma/plugin/cabby"
require "support/cabby_server"
require "support/skill_files"

# The agent skill (skills/cabby-rails) names only what exists: the agent-skills format, links,
# the server's flags, the gem's constants, methods, settings and messages, the generator's
# output and the versions the gem ships.
class SkillTest < ActiveSupport::TestCase
  include SkillFiles

  # Front matter fields the format defines (https://agentskills.io/specification).
  FIELDS = %w[name description license compatibility metadata allowed-tools].freeze
  # Names in inline code that are the browser's, not the client's.
  BROWSER_NAMES = %w[querySelector addEventListener fetchOptions].freeze
  LIB_FILES = Dir[File.expand_path("../../lib/**/*.rb", __dir__)].freeze
  CLIENT_FILES = Cabby::Rails::BrowserClient::FILES.values.map { |f| File.join(Cabby::Rails::BrowserClient::DIR, f) }
  GENERATORS = [Cabby::Generators::SetupGenerator, Cabby::Generators::ClientGenerator].freeze

  test "the front matter has what the agent-skills format asks for" do
    matter = front_matter

    assert_empty matter.keys - FIELDS
    assert_match(/\A[a-z0-9]+(-[a-z0-9]+)*\z/, matter["name"])
    assert_operator matter["name"].length, :<=, 64
    assert_equal File.basename(ROOT), matter["name"]
    assert_includes 1..1024, matter["description"].to_s.length
    assert_operator markdown.fetch("SKILL.md").lines.size, :<, 500
  end

  test "SKILL.md links every reference file, each one level down" do
    linked = links("SKILL.md").map { |target, _| target }.uniq

    assert_equal Dir[File.join(ROOT, "references/*.md")].map { |f| f.delete_prefix("#{ROOT}/") }.sort,
                 linked.grep(%r{\Areferences/}).sort
    assert(linked.all? { |target| target.count("/") <= 1 }, linked.inspect)
  end

  test "every relative link resolves inside the skill, anchors included" do
    markdown.each_key do |file|
      links(file).each do |target, anchor|
        # An anchor alone points into the file itself.
        path = File.expand_path(target.empty? ? File.basename(file) : target, File.dirname(File.join(ROOT, file)))

        assert path.start_with?("#{ROOT}/") && File.file?(path), "#{file}: #{target} does not resolve"
        assert_includes anchors(File.read(path)), anchor, "#{file}: no ##{anchor} in #{target}" if anchor
      end
    end
  end

  test "the files the skill points to exist" do
    named = inline_code.grep(%r{\A(?:references|scripts)/[\w./-]+\z}) + text.scan(%r{<this skill>/(\S+)}).flatten

    refute_empty named
    named.each { |path| assert File.file?(File.join(ROOT, path)), "no #{path} in the skill" }
  end

  test "every flag is the server's or a generator's" do
    options = GENERATORS.flat_map { |generator| generator.class_options.values }
    known = server_help.scan(/--([\w-]+)/).flatten +
            options.flat_map { |option| [option.name, *("skip-#{option.name}" if option.boolean?)] }
    # RuboCop's own flags, on its command line.
    used = text.lines.grep_v(/\brubocop\b/).join.scan(/(?<![\w-])--([a-z][\w-]*)/).flatten.uniq

    assert_empty used - known, "not in cabby --help or the generator's options"
  end

  test "every CABBY_ variable is the gem's or the server's" do
    known = server_help.scan(/\$(CABBY_\w+)/).flatten + LIB_FILES.flat_map { |f| File.read(f).scan(/CABBY_\w+/) }

    assert_empty text.scan(/\bCABBY_[A-Z_]+[A-Z]\b/).uniq - known
  end

  test "every Cabby constant, method and cop exists" do
    names = text.scan(/\bCabby(?:::[A-Z]\w*)*(?:\.[a-z_]\w*[?!]?)?/).uniq

    refute_empty names
    names.each do |name|
      constant, method = name.split(".")
      receiver = Object.const_get(constant)

      assert receiver.respond_to?(method), "#{constant} has no method #{method}" if method
    end
    text.scan(%r{\bCabby/(\w+)}).flatten.uniq.each do |cop|
      assert RuboCop::Cop::Cabby.const_defined?(cop, false), "no cop Cabby/#{cop}"
    end
  end

  test "every name in inline code is a setting, a method or a word the gem uses" do
    unknown = inline_code.grep(/\A[a-z_][a-z0-9]*(?:_[a-z0-9]+)+[?!]?\z/).uniq - ruby_names

    assert_empty unknown, "not a setting, a method or keyword of the gem, Action Cable, Action View or Turbo"
  end

  test "every key in a config/cabby.yml snippet is a setting" do
    snippets = blocks("yaml").select { |body| body.start_with?("# config/cabby.yml") }

    refute_empty snippets
    keys = snippets.flat_map { |body| body.scan(/^[ \t]+([a-z_]+):/).flatten }

    assert_empty keys - Cabby::Config::SETTINGS.keys.map(&:to_s)
  end

  test "the generator's command, pin, route and Puma block are written as it writes them" do
    generator = Cabby::Generators::SetupGenerator.new([], { "development" => "puma" }, destination_root: Dir.tmpdir)
    setup = markdown.fetch("references/setup.md")

    assert_includes setup, generator.send(:cabby_command)
    assert_includes setup, generator.send(:puma_plugin)
    assert_includes setup, Cabby::Generators::SetupGenerator::PIN.strip
    assert_includes setup, Cabby::Generators::SetupGenerator::PUMA_START
    assert_includes text, Cabby::Generators::SetupGenerator::MOUNT.strip
  end

  test "the versions are the ones the gem ships" do
    images = text.scan(%r{ghcr\.io/cabbyhq/cabby:(\d[\w.]*\w)}).flatten.uniq
    clients = text.scan(%r{`@cabby/web` (\d+\.\d+\.\d+)}).flatten.uniq

    assert_equal [Cabby::Rails::SERVER_VERSION], images
    assert_equal [Cabby::Rails::BrowserClient.version], clients, "the bundled client"
  end

  test "the browser client's names are in the bundled client" do
    client = CLIENT_FILES.map { |file| File.read(file) }.join("\n")
    javascript = (blocks("js").join("\n") + inline_code.join("\n")).gsub(%r{//.*$}, "")
    names = javascript.scan(/\b[a-z]+(?:[A-Z][a-z0-9]*)+\b/).uniq - BROWSER_NAMES

    refute_empty names
    assert_empty names.reject { |name| client.match?(/\b#{name}\b/) }, "not in the bundled client"
  end

  test "the Rails log lines are messages of the gem or of Action Cable" do
    action_cable = Dir[File.join(Gem.loaded_specs["actioncable"].full_gem_path, "lib/**/*.rb")]
    literals = string_literals(LIB_FILES + action_cable)
    lines = block_lines("rails-log")

    refute_empty lines
    lines.each { |line| assert literals.any? { |literal| literal.match?(line) }, "no such message: #{line}" }
  end

  test "the server log lines are the server's" do
    skip CabbyServer.skip_message unless CabbyServer.bin
    binary = File.binread(CabbyServer.bin)
    lines = block_lines("cabby-log")

    refute_empty lines
    lines.each do |line|
      words = line.sub(/\A(?:INF|WRN|ERR|DBG) /, "").split(%r{\w+://\S*|\.\.\.|["=(),:]|\d+})
      words.map(&:strip).select { |run| run.include?(" ") }.each do |run|
        assert binary.include?(run), "#{run.inspect} (#{line}) is not in #{CabbyServer.bin}"
      end
    end
  end

  private

  def server_help
    skip CabbyServer.skip_message unless CabbyServer.bin
    @server_help ||= Open3.capture2e(CabbyServer.bin, "--help").first
  end

  # [path, anchor] of the relative links in a file.
  def links(file)
    markdown.fetch(file).scan(/\]\(([^)\s]+)\)/).flatten.grep_v(/\A[a-z]+:/).map do |link|
      path, anchor = link.split("#", 2)
      [path, anchor]
    end
  end

  # GitHub's anchors for a file's headings.
  def anchors(text)
    text.gsub(FENCE, "").scan(/^#+ (.+)$/).flatten.map { |heading| heading.downcase.gsub(/[^\w\- ]/, "").tr(" ", "-") }
  end

  # Settings, the methods (and their keywords) of what an app's code calls, and the words of the
  # protocol the gem's code and end-to-end tests use.
  def ruby_names
    @ruby_names ||= begin
      ActionCable::Channel::Base && ActionCable::Connection::Base && ActionView::Base
      modules = [ActionCable::Channel::Base, ActionCable::Connection::Base, ActionView::Base,
                 ActionCable::Channel::TestCase, ActionCable::Connection::TestCase, ActionCable::TestHelper,
                 ActionCable::Server::Base, Turbo::Broadcastable::ClassMethods, Puma::DSL]
      singletons = [ActionCable::Channel::Base, ActionCable::Connection::Base, Turbo::StreamsChannel, Cabby, Cabby::Rails]
      methods = modules.flat_map { |m| methods_of(m) } + singletons.flat_map { |m| methods_of(m.singleton_class) }
      words = (LIB_FILES + Dir[File.expand_path("../integration/*.rb", __dir__)]).flat_map do |f|
        File.read(f).scan(/"([^"\n]*)"|:([a-z_]\w*)/).flatten.compact.flat_map { |s| s.scan(/\b[a-z_][a-z0-9_]*\b/) }
      end
      Cabby::Config::SETTINGS.keys.map(&:to_s) + methods + words
    end
  end

  def methods_of(mod)
    (mod.instance_methods + mod.private_instance_methods).flat_map do |name|
      [name.to_s] + mod.instance_method(name).parameters.map { |_, param| param.to_s }
    end
  end
end
