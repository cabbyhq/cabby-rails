module Cabby
  module Rails
    # The browser client the gem carries as assets, single-file builds of @cabby/web copied from
    # a cabby-web checkout (rake client:vendor): the client, and its Turbo stream source.
    module BrowserClient
      DIR = File.expand_path("../../../app/assets/javascripts", __dir__)
      # Each file by its import name, which its first line also carries with the version.
      FILES = { "@cabby/web" => "cabby-web.min.js", "@cabby/web/turbo" => "cabby-web-turbo.min.js" }.freeze
      # The repository a file's first line links to: its current home, or its old one in builds
      # made before it moved.
      REPOSITORY = %r{https://github\.com/(?:cabbyhq|DaniG2k)/cabby-web}

      # The @cabby/web version of the files, from the client's first line.
      def self.version = File.foreach(File.join(DIR, FILES.fetch("@cabby/web"))).first[%r{@cabby/web (\S+)}, 1]
    end
  end
end
