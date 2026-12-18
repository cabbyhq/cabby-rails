# Setting up an app

Ruby 3.2 or later, Rails 8.0 or 8.1.

```sh
bundle add cabby-rails
bin/rails g cabby:setup --development=puma     # or bin, docker, skip: see below
```

## What the generator changes

Running it again changes nothing (each file reports `identical`).

| File | Change |
|---|---|
| `config/cabby.yml` | Created (with Turbo, `turbo_streams_secret` too); an existing one is kept |
| `config/cable.yml` | `adapter: cabby` for development and production; the replaced adapter's settings commented out under a note; `test` left alone. Created when missing (`test: adapter: test`) |
| `config/routes.rb` | `mount Cabby::Rails::RPC => "/_cabby"` |
| `config/importmap.rb` | `pin "@cabby/web", to: "cabby-web.min.js"`. Without import maps it prints the `npm install` command instead ([frontend.md](frontend.md)) |
| `bin/cabby`, `.gitignore` | With `--development=bin` or `puma`: the binstub, and `/bin/dist/` ignored |
| `Procfile.dev` | With `bin`: a `cabby:` line (the file is created with `web: bin/rails server` when missing) |
| `config/puma.rb` | With `puma`: the plugin block below, before Solid Queue's plugin |

It ends with what is left to do: the keys, and how to start the server. It then points to
`bin/rails g cabby:client`, which sets up the browser client and runs `turbo_stream_from` on it
([frontend.md](frontend.md)).

## `--development`: how the server runs in development

| Value | Default when the app has | Start with |
|---|---|---|
| `bin` | `Procfile.dev` | `bin/dev` when it runs `Procfile.dev`, else `foreman start -f Procfile.dev` (the generator says which) |
| `puma` | `config/puma.rb` | `CABBY_IN_PUMA=1 bin/rails server` |
| `docker` | never the default | `docker compose up`, after adding the Compose snippet it prints |
| `skip` | neither file | the `cabby ...` command it prints, in a second terminal |

On a terminal it asks; without one (a script, an agent's shell) it takes the default. Pass the
option to choose.

The command it writes, with `--turbo_streams` only when Turbo is loaded:

```sh
bin/cabby --rpc_host=http://localhost:3000/_cabby --broadcast_adapter=http --turbo_streams --port=8080
```

- No keys on the command line: the server reads `CABBY_SECRET` and `CABBY_TURBO_STREAMS_SECRET`
  from its environment, as the app does. With `Procfile.dev`, export them where `bin/dev` runs.
- `--port=8080`: the server also reads `PORT`, which `bin/dev` sets for each process.
- `--broadcast_adapter=http`: without it the server also looks for Redis.
- More flags go on that line (in `Procfile.dev`, or in `cabby_command` in `config/puma.rb`):
  `--broker=memory` for presence and for clients that catch up after a reconnect.

## `bin/cabby`

Runs the server with every argument it gets. The first run downloads the server version this
gem was tested with (`Cabby::Rails::SERVER_VERSION`) into `bin/dist/`, checked against the
release's `SHA256SUMS`; later runs start offline.

- Another version: edit the `version = ...` line in `bin/cabby`: a full version (`"0.10.0"`), or
  `"0.10"` for the latest 0.10.x (listed with `git ls-remote`).
- `CABBY_RELEASES_URL`: a mirror serving the same `releases/download/v<version>/<file>` paths.
- Prebuilt servers: Linux x86_64 and arm64 (glibc), macOS on Intel and Apple silicon. Elsewhere it
  stops with a message pointing at <https://docs.cabbyhq.com/install>; run `cabby` instead.
- `bin/cabby --version` prints `cabby <version> ...`; `bin/cabby --help` lists every flag
  with its `CABBY_*` variable.

## `plugin :cabby` (Puma 6 or later)

What `--development=puma` adds to `config/puma.rb`:

```ruby
# Run the Cabby server with Puma in development: CABBY_IN_PUMA=1 bin/rails server
if ENV["CABBY_IN_PUMA"]
  plugin :cabby
  cabby_command "bin/cabby --rpc_host=http://localhost:3000/_cabby --broadcast_adapter=http --turbo_streams --port=8080"
end
```

- The server starts once Puma has booted and stops once Puma has stopped. It keeps running
  across `bin/rails restart`; Ctrl-C reaches Puma only; a server a killed Puma left running is
  stopped at the next start.
- The server gets the app's keys in its environment, so keys kept in the credentials reach it;
  not in cluster mode without `preload_app!` (Puma logs a line), and a changed key needs Puma
  stopped and started again (the server survives `bin/rails restart`).
- `cabby_command` (default `bin/cabby`, run by the shell), `cabby_log` (default: Puma's
  output), `cabby_pidfile` (default `tmp/pids/cabby.pid`).

## `config/cabby.yml` and the secret

The app's settings: one section per environment (ERB, a `default` section merged with an
alias), then `CABBY_*` variables over the file, then `Cabby.configure { |config| ... }` in an
initializer over both. A key the gem does not know stops the boot with
`Cabby::ConfigurationError`. Every setting, its variable and its default: the README's
"Configuration" section.

The generated file reads the secret, and with Turbo the key for Turbo Streams names, from the
environment or the credentials, never a literal:

```yaml
default: &default
  secret: <%= ENV.fetch("CABBY_SECRET") { Rails.application.credentials.dig(:cabby, :secret) } %>
  turbo_streams_secret: <%= ENV.fetch("CABBY_TURBO_STREAMS_SECRET") { Rails.application.credentials.dig(:cabby, :turbo_streams_secret) } %>
```

```sh
export CABBY_SECRET=$(bin/rails secret)                  # once; the same value for the app and the server
export CABBY_TURBO_STREAMS_SECRET=$(bin/rails secret)    # with Turbo; another value, shared the same way
```

`bin/rails secret` prints a new value each time: generate it once and give that value to every
process (the app, `bin/rails runner`, the server). From the one secret the gem and the server
derive the RPC bearer (`http_rpc_secret`), the broadcast key (`broadcast_key`), the key for
signed stream names (`streams_secret`) and the key for tokens (`jwt_secret`); set those only to
give them values of their own. `secret: none` counts as unset; `none` for one of the others
turns that key off, with no fallback to the secret.

Without a secret the `/_cabby` endpoint answers only in development and test; elsewhere it
refuses every call and logs why ([troubleshooting.md](troubleshooting.md)).

Settings agents change most:

| Setting | For |
|---|---|
| `url` | The browsers' WebSocket URL (`ws://localhost:8080/cable` in the generated development section); given to Action Cable unless the app sets `config.action_cable.url` |
| `broadcast_adapter`, `broadcast_url` | How broadcasts reach the server ([broadcasting.md](broadcasting.md)) |
| `turbo_streams` | `false` leaves Turbo's key alone ([frontend.md](frontend.md)) |
| `turbo_streams_since` | `true`: `turbo_stream_from` renders `since`, the page catches up from its render; needs `cabby:client` and a broker ([frontend.md](frontend.md)) |
| `jwt_ttl`, `jwt_param`, `jwt_secret` | Tokens ([identification.md](identification.md)) |
