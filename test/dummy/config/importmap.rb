# What bin/rails g cabby:setup and cabby:client add to an app's import map, plus the optional
# @cabby/web modules the gem also carries.
pin "@cabby/web", to: "cabby-web.min.js"
pin "@cabby/web/turbo", to: "cabby-web-turbo.min.js"
pin "@cabby/web/msgpack", to: "cabby-web-msgpack.min.js"
pin "@cabby/web/protobuf", to: "cabby-web-protobuf.min.js"
pin "@cabby/web/long-polling", to: "cabby-web-long-polling.min.js"
