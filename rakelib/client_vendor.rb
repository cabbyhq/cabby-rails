require "fileutils"
require "json"
require "open3"
require_relative "../lib/cabby/rails/browser_client"

# Copies the single-file builds of @cabby/web (dist/cabby-web.min.js, the client, and
# dist/cabby-web-turbo.min.js, its Turbo stream source) from a cabby-web checkout into the gem,
# with the commit they were built from added to each banner. The checkout must be at the stated
# version, committed, and built (npm run build); both files are checked before either is written.
class ClientVendor
  class Error < StandardError; end

  FILES = Cabby::Rails::BrowserClient::FILES
  REPOSITORY = Cabby::Rails::BrowserClient::REPOSITORY

  def initialize(checkout:, version:, target: Cabby::Rails::BrowserClient::DIR)
    @checkout = File.expand_path(checkout)
    @version = version.to_s
    @target = target
  end

  def call
    check_version
    raise Error, "#{@checkout} has uncommitted changes" unless git("status", "--porcelain").empty?

    commit = git("rev-parse", "HEAD").strip
    sources = FILES.to_h { |name, file| [file, built(name, file)] }
    FileUtils.mkdir_p(@target)
    sources.each do |file, source|
      File.write(File.join(@target, file), source.sub(%r{ \*/\n}, " | commit #{commit} */\n"))
    end
    commit
  end

  private

  def check_version
    package = JSON.parse(File.read(File.join(@checkout, "package.json")))
    return if package["version"] == @version

    raise Error, "#{@checkout} is @cabby/web #{package["version"]}, not #{@version}"
  end

  # dist/<file>, whose banner names the import name and the version.
  def built(name, file)
    path = File.join(@checkout, "dist", file)
    raise Error, "#{path} is missing: run npm run build in #{@checkout}" unless File.file?(path)

    source = File.read(path)
    banner = %r{\A/\*! #{Regexp.escape(name)} #{Regexp.escape(@version)} \| MIT License \| #{REPOSITORY} \*/\n}
    raise Error, "#{path} was not built for #{@version}: run npm run build" unless source.match?(banner)

    source
  end

  def git(*args)
    out, status = Open3.capture2e("git", "-C", @checkout, *args)
    raise Error, "git #{args.join(" ")} failed in #{@checkout}: #{out}" unless status.success?

    out
  end
end
