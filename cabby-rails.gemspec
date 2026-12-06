require_relative "lib/cabby/rails/version"

Gem::Specification.new do |spec|
  spec.name = "cabby-rails"
  spec.version = Cabby::Rails::VERSION
  spec.authors = ["Daniele Pestilli"]
  spec.summary = "Rails integration for Cabby, the real-time server"
  spec.description = "Runs a Rails app's Action Cable connections and channels for Cabby over HTTP RPC, " \
                     "in pure Ruby."
  spec.homepage = "https://cabbyhq.com"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.metadata["source_code_uri"] = "https://github.com/cabbyhq/cabby-rails"
  spec.metadata["changelog_uri"] = "https://github.com/cabbyhq/cabby-rails/blob/main/CHANGELOG.md"
  spec.metadata["bug_tracker_uri"] = "https://github.com/cabbyhq/cabby-rails/issues"
  spec.metadata["documentation_uri"] = "https://docs.cabbyhq.com/rails"

  spec.files = Dir["{app,lib,skills}/**/*"].select { |f| File.file?(f) } + %w[LICENSE README.md CHANGELOG.md]
  spec.require_paths = ["lib"]

  spec.add_dependency "actioncable", ">= 8.0", "< 9"
  spec.add_dependency "activesupport", ">= 8.0", "< 9"
  spec.add_dependency "globalid", ">= 1.1", "< 2"
  spec.add_dependency "railties", ">= 8.0", "< 9"
end
