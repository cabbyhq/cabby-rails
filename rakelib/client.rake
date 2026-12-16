require_relative "client_vendor"

namespace :client do
  desc "Copy the @cabby/web standalone builds from a cabby-web checkout: " \
       "rake client:vendor[../cabby-web,0.6.0]"
  task :vendor, %i[checkout version] do |_task, args|
    abort "usage: rake client:vendor[<cabby-web checkout>,<version>]" unless args[:checkout] && args[:version]

    commit = ClientVendor.new(checkout: args[:checkout], version: args[:version]).call
    ClientVendor::FILES.each do |name, file|
      puts "#{File.join(Cabby::Rails::BrowserClient::DIR, file)}: #{name} #{args[:version]} (#{commit})"
    end
  rescue ClientVendor::Error => e
    abort e.message
  end
end
