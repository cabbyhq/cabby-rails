require "test_helper"

# The @cabby/web files the gem carries (the client, its Turbo stream source, optional binary
# codecs and HTTP long polling), as an app with import maps gets them.
class BrowserClientTest < ActionDispatch::IntegrationTest
  FILES = Cabby::Rails::BrowserClient::FILES

  test "the gem carries all files, each with the cabby-web version and commit it was built from" do
    first_lines = FILES.map do |name, file|
      path = File.join(Cabby::Rails::BrowserClient::DIR, file)

      assert File.file?(path), "#{path} is missing: rake client:vendor[<cabby-web checkout>,<version>]"
      assert_match banner(name), File.read(path)
      File.foreach(path).first
    end

    assert_equal 1, first_lines.map { |line| line.sub(%r{\A/\*! \S+}, "") }.uniq.size,
                 "all files come from one version and commit: #{first_lines.inspect}"
    assert_equal first_lines.first[%r{@cabby/web (\S+)}, 1], Cabby::Rails::BrowserClient.version
  end

  test "all files are on the app's asset path" do
    FILES.each_value do |file|
      asset = Rails.application.assets.load_path.find(file)

      assert asset, "#{file} is not on the asset path"
      assert_equal File.join(Cabby::Rails::BrowserClient::DIR, file), asset.path.to_s
    end
  end

  test "all files are precompiled" do
    assert_empty FILES.values - Rails.application.config.assets.precompile
  end

  test "import map pins resolve to the vendored files, served as JavaScript" do
    imports = JSON.parse(Rails.application.importmap.to_json(resolver: ActionController::Base.helpers))["imports"]

    FILES.each do |name, file|
      path = imports.fetch(name)

      assert_match %r{\A/assets/#{Regexp.escape(file.delete_suffix(".js"))}-\w+\.js\z}, path

      get path

      assert_equal 200, response.status
      assert_equal "text/javascript", response.media_type
      assert_match banner(name), response.body
    end
  end

  private

  def banner(name)
    %r{\A/\*! #{Regexp.escape(name)} (\d+\.\d+\.\d+) \| MIT License \| #{Cabby::Rails::BrowserClient::REPOSITORY} \| commit ([0-9a-f]{40}) \*/\n}
  end
end
