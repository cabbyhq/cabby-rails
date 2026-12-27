# Changelog

## 0.7.4 (2026-12-27)

Defaults to Cabby 1.4.0.

- `bin/cabby` installs Cabby 1.4.0 by default, and `cabby:setup` suggests the
  `ghcr.io/cabbyhq/cabby:1.4.0` Docker image.

## 0.7.3 (2026-12-26)

Defaults to Cabby 1.3.0.

- `bin/cabby` installs Cabby 1.3.0 by default, and `cabby:setup` suggests the
  `ghcr.io/cabbyhq/cabby:1.3.0` Docker image.

## 0.7.2 (2026-12-18)

Defaults to Cabby 1.0.0.

- `bin/cabby` installs Cabby 1.0.0 by default, and `cabby:setup` suggests the
  `ghcr.io/cabbyhq/cabby:1.0.0` Docker image.

## 0.7.1 (2026-12-18)

Defaults to Cabby 0.10.0.

- `bin/cabby` installs Cabby 0.10.0 by default, and `cabby:setup` suggests the
  `ghcr.io/cabbyhq/cabby:0.10.0` Docker image.
- The Kamal accessory example in `skills/cabby-rails` binds port 8080 to `127.0.0.1` behind a
  TLS proxy.

## 0.7.0 (2026-12-16)

Defaults to Cabby 0.9.0 and ships `@cabby/web` 0.6.0, including the optional binary codec and
HTTP long-polling fallback modules as vendored assets.

- `bin/cabby` installs Cabby 0.9.0 by default, and `cabby:setup` suggests the
  `ghcr.io/cabbyhq/cabby:0.9.0` Docker image.
- The bundled browser client is `@cabby/web` 0.6.0. Alongside `cabby-web.min.js` and
  `cabby-web-turbo.min.js`, the gem now carries `cabby-web-msgpack.min.js` (`@cabby/web/msgpack`),
  `cabby-web-protobuf.min.js` (`@cabby/web/protobuf`), and `cabby-web-long-polling.min.js`
  (`@cabby/web/long-polling`) on the asset path and precompile list for import-map apps that opt in.
- `rake client:vendor` copies and stamps all five `@cabby/web` standalone builds.

## 0.6.0 (2026-12-15)

Defaults to Cabby 0.8.0 (including Intel macOS downloads), ships `@cabby/web` 0.5.0, keeps
session IDs bare across Rails headers, broadcasts, and RPC logs, and points all gem URLs at
`cabbyhq`.

- The bundled browser client is `@cabby/web` 0.5.0 (`sessionId` and Turbo's `X-Socket-ID` omit
  the restore token, and `session_moved` starts a fresh session).
- `bin/cabby` installs Cabby 0.8.0 by default, including the new Intel macOS build.
  `cabby:setup` suggests the 0.8.0 Docker image.
- When a client sends a signed `X-Socket-ID`, Rails keeps only the session id in the request,
  `Cabby::Rails.current_sid` and broadcast exclusions. RPC log tags and notifications also use
  the bare id. The welcome message retains the full value for reconnects.
- The gem's links, the `@cabby/web` install command and the Docker image that `cabby:setup`
  suggests point to the `cabbyhq` GitHub organization: `github.com/cabbyhq/cabby-rails` and
  `ghcr.io/cabbyhq/cabby`. `bin/cabby` downloads from `github.com/cabbyhq/cabby-releases`.
- `cabby:setup` writes server commands without `--secret` and `--turbo_streams_secret`: the
  server reads `CABBY_SECRET` and `CABBY_TURBO_STREAMS_SECRET` from its environment.
  `plugin :cabby` gives the server it starts the app's keys (`secret`, `turbo_streams_secret`
  and the others it shares with the server) in its environment, so keys kept only in the
  credentials reach the server too; a key set to `nil` in `Cabby.configure` goes to the server
  empty, which it reads as no key. `cabby:setup`'s next steps say that only
  `--development=puma` gives the server keys kept in the credentials.
  The generator leaves commands it wrote before as they are, and they keep working; with
  `plugin :cabby` or with the keys exported, the two flags can be deleted from them by hand.
- With the `http` broadcaster, a disconnect command (`Cabby.disconnect`,
  `remote_connections.where(...).disconnect`) answered with 503 is sent once more, after a
  `Retry-After` (at most 1 second) or a quarter of a second without one, then raises
  `Cabby::BroadcastError` as before. Cabby answers 503 to a disconnect command it delivered but
  could not keep across restarts, so sending that command again is safe. Other broadcasts
  answered with 503 raise at once, as before.
- `bin/cabby` follows the redirects of an https download (the server archive and `SHA256SUMS`)
  only to https addresses: a redirect to another scheme stops the install with an error, as a
  redirect with no `Location`, or one that is not an address, now does too.

## 0.5.2 (2026-12-02)

`bin/cabby` installs Cabby 0.6.0, and `cabby:setup` gives Turbo Streams a key of their own.

- `bin/cabby` and the Docker image that `cabby:setup` suggests are Cabby 0.6.0, which changes
  some defaults: the README's "Upgrading to Cabby 0.6" says what a Rails app may have to change.
  A partial pin takes the latest release of its minor version: `"0.6"` takes the latest 0.6.x.
- `cabby:setup`, in apps with Turbo: `config/cabby.yml` reads `turbo_streams_secret` from
  `CABBY_TURBO_STREAMS_SECRET` (or the credentials), the server command adds
  `--turbo_streams_secret=$CABBY_TURBO_STREAMS_SECRET`, the Docker Compose snippet gives the
  variable to the app and the server alike, and the next steps export it. With one key, a page's
  Turbo Streams name is also a `$pubsub` signed name, which gives presence on its stream, and
  Cabby 0.6 warns about it at startup. Apps set up before keep working; the README says how to
  switch.
- `none` for `streams_secret` or `turbo_streams_secret` turns that key off, with no fallback to
  `secret`, as Cabby does: with `turbo_streams_secret: none` the gem gives Turbo no key (it gave
  it the secret), and with `streams_secret: none` `Cabby.sign_stream` raises
  `Cabby::ConfigurationError`.
- README and skill: whispers reach only the subscriptions that take whispers on their stream
  (`--whisper_compat_0_5` while 0.5 and 0.6 servers run side by side), and an upgrade table for
  the Turbo Streams key, server-generated session ids, Redis certificates checked over TLS, the
  pending size limit for SSE, Durable Streams and Pusher clients, and NATS reconnects without a
  limit.

## 0.5.1 (2026-11-30)

The bundled browser client is `@cabby/web` 0.4.1, and `bin/cabby` installs Cabby 0.5.11.

- `@cabby/web` 0.4.1: the session header (`X-Socket-ID`) that `cabby:client`'s module adds to
  Turbo's requests goes only to the page's own origin, and a subscribe the server leaves
  unanswered (the app failed while handling it) is sent again after 1 to 2 seconds, then with
  growing waits, instead of leaving the subscription pending.
- `bin/cabby` and the Docker image that `cabby:setup` suggests are Cabby 0.5.11, which fixes
  the catch-up after a pub/sub outage (messages are no longer lost when the connection drops
  again before the catch-up is done) and turns on TCP keep-alive for accepted connections.

## 0.5.0 (2026-11-30)

A server-rendered page gets the Turbo Stream broadcasts made between its render and its
subscribe. The bundled browser client is `@cabby/web` 0.4.0.

- `turbo_stream_from` renders `since` (whole unix seconds, floored) when the new
  `turbo_streams_since` setting is on (`CABBY_TURBO_STREAMS_SINCE`; off by default), or per call:
  `since: true` (the time of the render), `since: false`, or a `Time` or unix seconds of the app's
  own. The browser client's element (`cabby:client`) then asks the server for what was
  broadcast to its stream since then, also across Turbo Drive visits. Without `since` the tag is
  turbo-rails' own. The server needs a broker: without one each first request is refused
  (`cabby:history` `{ ok: false, initial: true }`, a warning in the server's log).
- `cabby:client` and the generated `config/cabby.yml` mention the setting; a module written by
  `cabby:client` in 0.4.0 is still the one it writes.
- README and skill: the setting and the option, the `cabby:history` event and two ways to react
  to a failed catch-up without a loop, the broker, cached fragments and the two clocks.
- The bundled browser client is `@cabby/web` 0.4.0: `since` on `<turbo-cable-stream-source>`,
  the `cabby:history` event, and `since` for the client's own subscriptions.

## 0.4.0 (2026-11-30)

Turbo Streams run on the browser client: one connection, Turbo Stream actions recovered after a
reconnect, and broadcasts to others that leave out the page that made the request. The bundled
browser client is `@cabby/web` 0.3.0.

- `bin/rails g cabby:client`: `app/javascript/cabby.js`, which creates the `@cabby/web` client
  from the layout's `action_cable_meta_tag` (with `refreshToken: tokenFromPage()` for
  `action_cable_with_jwt_meta_tag` and `cabby_token_meta_tag`) and, with Turbo, calls
  `startTurboStreams`; `import "cabby"` as the first import of `app/javascript/application.js`,
  before `@hotwired/turbo-rails`; the pins of `@cabby/web`, `@cabby/web/turbo` and `cabby`.
  `--skip-turbo` (the default without turbo-rails) writes the client alone. The import goes
  before every other import, so the module runs first whatever the file imports. When
  `application.js` is missing, does not import `@hotwired/turbo-rails` or imports `cabby` after
  something else, or `cabby.js` exists with other content, it changes no file and prints the steps
  to take by hand; with a JavaScript bundler it prints the `npm install` command and the module.
  When no layout or helper renders `action_cable_meta_tag` (or `action_cable_with_jwt_meta_tag`),
  it says to add one. Running it again changes nothing. `cabby:setup` points to it.
- With it, `to_others: true` and `Cabby::Rails.broadcasting_to_others` leave the page that made a
  request out of the Turbo broadcasts made in that request (Turbo's requests carry the client's
  session id as `X-Socket-ID`); a broadcast made in a job still reaches it. The README no longer
  asks for a `turbo:before-fetch-request` listener.
- The gem carries `cabby-web-turbo.min.js` (`@cabby/web/turbo`) next to `cabby-web.min.js`, on
  the asset path and in the precompile list. `rake client:vendor` copies both and records the
  version and commit in each.
- The bundled browser client is `@cabby/web` 0.3.0, which also asks again from the same point
  after a history request that got no answer; the `npm install` line the generators print
  follows the bundled version.

## 0.3.0 (2026-11-30)

The server runs in development with no manual install, and Rails channels get presence,
whispers, tokens and broadcasts to everyone but the sender. The bundled browser client is
`@cabby/web` 0.2.0, and `bin/cabby` installs Cabby 0.5.9.

- `bin/cabby` runs the Cabby server, installed in `bin/dist/` on its first run: the version
  this gem was tested with (0.5.9) unless the binstub pins another (`"0.5"` takes the latest
  0.5.x), for Linux x86_64 and arm64 and macOS on Apple silicon, checked against the release's
  `SHA256SUMS` (a mismatch installs nothing). A full version comes from the release's files
  with no API call; a partial one lists the repository's tags with `git`. `CABBY_RELEASES_URL`
  points at a mirror that serves the same files. It replaces the installed server when the pinned
  version changes, starts offline once installed, and becomes the server, so every argument and
  signal reaches it. It loads the gem, not Rails.
- `plugin :cabby` for `config/puma.rb` (Puma 6 or later) starts the server once Puma has booted
  and stops it once Puma has stopped. It keeps running across `bin/rails restart`, Ctrl-C reaches
  Puma only, and a server left by a killed Puma is stopped at the next start. Settings:
  `cabby_command`, `cabby_log`, `cabby_pidfile`.
- `bin/rails g cabby:setup --development=bin|puma|docker|skip`: a `cabby:` line in
  `Procfile.dev`, the plugin in `config/puma.rb` (before Solid Queue's), a Docker Compose snippet,
  or nothing. Without the option it follows the app (`Procfile.dev`, else `config/puma.rb`) and
  asks only on a terminal. It writes `bin/cabby` and git-ignores `bin/dist/`.
- The `cabby` command the generator prints adds `--broadcast_adapter=http` (without it the server
  also looks for Redis) and `--port=8080` (the server reads `PORT`, which `bin/dev` sets).
- `cabby:setup` puts the import map pin on a line of its own when `config/importmap.rb` lacks a
  final newline.
- Presence from a channel: `join_presence(stream = nil, id: user_presence_id, info: user_presence_info)`
  and `leave_presence(id = user_presence_id)`, with `user_presence_id` and `user_presence_info`
  defined by the app. The id is sent as a string. Needs a broker on the server. With Cabby 0.5.9
  and later, a member the channel joined is not changed by the client's own `join` and `leave`
  commands.
- Whispers on a channel's stream: `stream_from name, whisper: true` and
  `stream_for record, whisper: true`. One whisper stream per subscription (the last one asked
  for); stopping it stops the whispers.
- `Cabby.jwt(**identifiers)`, `action_cable_with_jwt_meta_tag` and `cabby_token_meta_tag`: a
  token Cabby verifies with `--jwt_secret` (or `--secret`) to identify the client without calling
  `connect`. The identifiers are encoded as `connect` answers them. New settings `jwt_secret`,
  `jwt_param` (`jid`) and `jwt_ttl` (3600 seconds).
- `to_others: true` and `exclude_socket:` on `ActionCable.server.broadcast` and on a channel's
  `broadcast_to`, and `Cabby::Rails.broadcasting_to_others { ... }` for broadcasts made by other
  code, such as Turbo's. Every broadcaster carries the exclusion.
- The `X-Socket-ID` header of an HTTP request is `Cabby::Rails.current_sid` while the app
  handles it (a Rack middleware the gem adds). Jobs do not carry it.
- Opt-in checks for channel code that does not work when each call has a new channel instance:
  instance variables set in one call and read in a later one, `periodically` timers, and
  `stream_from`/`stream_for` with a callback or a coder other than `ActiveSupport::JSON`.
  - RuboCop cops `Cabby/InstanceVariables`, `Cabby/PeriodicTimers` and `Cabby/StreamCallbacks`:
    `rubocop -r cabby/rails/rubocop --only Cabby`, or `require:` in `.rubocop.yml`. RuboCop is
    not a dependency of the gem.
  - Runtime checks: `require "cabby/rails/compatibility"` (in development and test) makes such
    code raise `Cabby::CompatibilityError` where it runs, on Cabby and in Action Cable's channel
    tests.
- The `periodically` warning, still logged without the checks, says what the checks say.
- The browser client that ships with the gem is `@cabby/web` 0.2.0: a message that arrives
  after a later one of its stream is delivered, `refreshToken` and `tokenFromPage()`.
- An agent skill ships with the gem, `skills/cabby-rails` in the agent skills format: setting up
  an app, channels, presence and whispers, broadcasting, tokens, Turbo and the browser client,
  deploying with Kamal, testing, troubleshooting by symptom with the log line to look for, and a
  check to run in development (`scripts/watch.mjs` waits for a broadcast). Tests keep its flags,
  constants, methods, settings, messages and versions true to the gem and the server.

## 0.2.1 (2026-11-29)

- `bin/rails g cabby:setup` comments out the settings of the adapter it replaces in
  `config/cable.yml` (a Redis `url` and `channel_prefix`, Solid Cable's `connects_to`, ...) under
  a note, instead of leaving them next to `adapter: cabby`, which reads none of them. A section
  that already uses `adapter: cabby` is left as it is.

## 0.2.0 (2026-11-29)

The browser client comes with the gem, and sessions are restored after a reconnect.

- The welcome message carries the session id, so clients on the extended protocol can restore
  their session after a reconnect.
- The browser client `@cabby/web` (0.1.0) ships with the gem as an asset;
  `bin/rails g cabby:setup` pins it in `config/importmap.rb` when the app has one, so
  `import { createClient } from "@cabby/web"` needs no npm step.
- Rails 8.0 or later is required; 0.1.0 also accepted Rails 7.2.

## 0.1.0 (2026-11-28)

The first release: a Rails app runs on Cabby with its own connections and channels.

- The RPC endpoint, `mount Cabby::Rails::RPC => "/_cabby"`: Cabby calls it to run the app's
  `ApplicationCable::Connection` and channels (connect, subscribe, perform, unsubscribe,
  disconnect), inside the Rails executor, with cookies, the session, headers and params.
- Authentication with the secret shared with the server; without one, the endpoint answers only
  in development and test.
- A rejected subscription starts no streams.
- `state_attr_accessor` on connections and channels, kept by the server between calls; records
  as tagged GlobalIDs, strings always strings.
- Deterministic identifiers, so remote disconnects match the connection.
- `adapter: cabby` for Action Cable: `ActionCable.server.broadcast`, `broadcast_to`, Turbo's
  broadcasts and `remote_connections.where(...).disconnect` reach the server.
- `Cabby.broadcast`, `Cabby.broadcast_batch` and `Cabby.disconnect`, with `exclude_socket:` and
  `Cabby::Rails.current_sid`.
- Broadcasters: HTTP (default), PostgreSQL (sent only if the transaction commits), Redis
  streams, Redis pub/sub and NATS.
- `config/cabby.yml` per environment, under `CABBY_*` variables and `Cabby.configure`, with the
  server's own variable names and defaults; `url` for the browsers' WebSocket URL.
- Signed streams: `Cabby.sign_stream`, `Cabby.verify_stream` and `cabby_signed_stream_name`.
- Turbo: works with no setup; with a secret, Turbo gets the key the server's `--turbo_streams`
  verifies with.
- `bin/rails g cabby:setup`.
