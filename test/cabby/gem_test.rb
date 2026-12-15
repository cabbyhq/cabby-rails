require "test_helper"

class GemTest < Minitest::Test
  def test_version
    assert_equal "0.6.0", Cabby::Rails::VERSION
  end

  def test_the_gemspec_depends_only_on_the_four_runtime_gems
    spec = Gem::Specification.load(File.expand_path("../../cabby-rails.gemspec", __dir__))

    assert_equal "cabby-rails", spec.name
    assert_equal "MIT", spec.license
    assert_equal %w[actioncable activesupport globalid railties], spec.runtime_dependencies.map(&:name).sort
    assert spec.required_ruby_version.satisfied_by?(Gem::Version.new("3.2.0"))
    refute spec.required_ruby_version.satisfied_by?(Gem::Version.new("3.1.9"))
  end

  def test_the_packaged_files_are_the_library_and_its_documents
    spec = Gem::Specification.load(File.expand_path("../../cabby-rails.gemspec", __dir__))

    assert_includes spec.files, "lib/cabby-rails.rb"
    assert_includes spec.files, "LICENSE"
    assert(spec.files.none? { |f| f.start_with?("test/") }, "tests are not packaged")
  end

  def test_the_browser_client_is_packaged
    spec = Gem::Specification.load(File.expand_path("../../cabby-rails.gemspec", __dir__))

    assert_includes spec.files, "app/assets/javascripts/cabby-web.min.js"
    assert_includes spec.files, "app/assets/javascripts/cabby-web-turbo.min.js"
    assert(spec.files.none? { |f| f.start_with?("rakelib/") }, "the vendoring task is not packaged")
  end

  def test_the_agent_skill_is_packaged
    spec = Gem::Specification.load(File.expand_path("../../cabby-rails.gemspec", __dir__))
    root = File.expand_path("../..", __dir__)
    skill = Dir[File.join(root, "skills/**/*")].select { |f| File.file?(f) }.map { |f| f.delete_prefix("#{root}/") }

    assert_includes skill, "skills/cabby-rails/SKILL.md"
    assert_empty skill - spec.files
  end
end
