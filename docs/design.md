# cabby-rails: design note

A pure-Ruby Rails integration for [Cabby](https://cabbyhq.com): no gRPC, no native extensions,
no other integration gem underneath. A Rails app adopts Cabby with Cabby's own names:
`adapter: cabby`, `/_cabby`, `config/cabby.yml`, `CABBY_*`.

Everything below was checked against the Cabby server source (0.5.3): `crates/cabby-server/src/rpc/http.rs`,
`rpc/mod.rs`, `crates/cabby-core/proto/rpc.proto`, `crates/cabby-core/src/protocol.rs`,
`crates/cabby-core/src/utils/message_verifier.rs`, `crates/cabby-server/src/broadcast.rs`,
`postgres/broadcast.rs`, `cli/options.rs`, `node/app.rs` and `server/request.rs`.

## 1. The HTTP RPC contract (what Cabby sends, what it expects back)

Cabby started with `--rpc_host=http://app.example/_cabby` calls:

| Call | Request | Answer |
|---|---|---|
| `POST /_cabby/connect` | `{"env": Env}` | `{"status", "identifiers", "transmissions", "error_msg", "env": {"cstate"}}` |
| `POST /_cabby/command` | `{"command", "identifier", "connection_identifiers", "data", "env": Env}` | `{"status", "disconnect", "stop_streams", "streams", "stopped_streams", "transmissions", "error_msg", "env": {"cstate", "istate"}, "presence"}` |
| `POST /_cabby/disconnect` | `{"identifiers", "subscriptions": [...], "env": Env}` | `{"status", "error_msg"}` |

- `Content-Type: application/json`. Keys are snake_case; the server leaves empty values out of a
  request, so every key is optional when reading. Unknown keys in an answer are ignored and
  `null` counts as unset.
- `Env` is `{"url", "headers": {name => value}, "cstate": {k => v}, "istate": {k => v}}`. For a
  command, `istate` is the state of that channel. For a disconnect, `istate` maps each
  subscription identifier to the JSON of its state. In an answer, a state value of `""` removes
  that key on the server.
- `headers` holds only the client headers named by the server's `--headers` (default `cookie`),
  with lower-case names, plus `REMOTE_ADDR`. An app that reads another header in `connect`
  runs Cabby with that header listed (`--headers=cookie,x-tenant`).
- `status` is an integer: `0` error, `1` success, `2` failure. Anything else reads as an error.
  For a command answered with error the server applies nothing else from the answer; for
  success and failure it applies the streams, transmissions and state, so a failure must not
  list streams it does not want started.
- `command` is `subscribe`, `unsubscribe` or `message` (`data` is the JSON string the client sent).
- `transmissions` are the JSON strings to send to the client, in order.
- `identifiers` is an opaque string the server hands back as `connection_identifiers` /
  `identifiers`; the gem chooses its format (section 3).
- Headers: `Authorization: Bearer <secret>` when a secret is configured, and one
  `x-anycable-meta-<key>` header per metadata pair. Today those are `sid` (the session id) and
  `protov`. The gem reads `x-cabby-meta-<key>` first and falls back to `x-anycable-meta-<key>`.
- HTTP statuses the server understands: `200` (decode the answer), `401` (not authenticated),
  `400`/`422` (invalid argument), anything else (unknown error). Application-level outcomes
  (a rejected connection, a rejected subscription, an exception in a channel) are `200` with a
  status in the body.
- There is no field for a "disconnect interest" in this contract: for sessions authenticated over
  RPC the server calls `/disconnect` according to its own `--disconnect_mode` (`auto` calls it).
  Settled: the gem always answers `/disconnect`, and the server's `--disconnect_mode` alone
  decides whether it is called; an app that needs no disconnect callbacks runs Cabby with
  `--disconnect_mode=never`.

### Secrets

| Purpose | Explicit setting | Derived when only the application secret is set |
|---|---|---|
| RPC bearer | `http_rpc_secret` (`CABBY_HTTP_RPC_SECRET`, server `--http_rpc_secret`) | lowercase hex of `HMAC-SHA256(key: secret, message: "rpc-cable")` |
| Broadcast bearer | `broadcast_key` (`CABBY_BROADCAST_KEY`, server `--broadcast_key`) | lowercase hex of `HMAC-SHA256(key: secret, message: "broadcast-cable")` |
| Signed stream names | `streams_secret` | the application secret itself |

A signed stream name is `Base64(JSON(name)) + "--" + hex(HMAC-SHA256(key, Base64 part))`, the
format of `ActiveSupport::MessageVerifier` with SHA256 and JSON.

The value `none` turns a secret off, on the server and in the gem, with no fallback to the
application secret (`CABBY_HTTP_RPC_SECRET=none` with a secret set: no bearer is sent or
expected). The same holds for the stream keys, `streams_secret` and `turbo_streams_secret`.

The endpoint compares the bearer with `ActiveSupport::SecurityUtils.secure_compare`. With a
secret configured, a missing or wrong bearer is `401`. With no secret at all it answers only
in development and test (`Rails.env.local?`); in every other environment (production, staging,
preview) it is `401`, with no setting to open it, and the boot log and each refused call say
why: an open RPC endpoint lets anyone act as any user. Request bodies
are read up to 16 MiB (the server's own bound on an answer); a larger body is `413`, a body that
is not a JSON object is `400`.

## 2. Layout

```
lib/cabby-rails.rb                      # entry point
lib/cabby.rb                            # Cabby.config, Cabby.configure, Cabby.broadcast, Cabby.disconnect
lib/cabby/config.rb                     # config/cabby.yml (per environment, ERB) < CABBY_* < configure block
lib/cabby/secrets.rb                    # the two derivations above
lib/cabby/signed_streams.rb             # Cabby.sign_stream, Cabby.verify_stream
lib/cabby/jwt.rb                        # Cabby.jwt: tokens the server identifies clients with
lib/cabby/rails/railtie.rb              # Railtie: the config file, state accessors, the helper, wiring
lib/cabby/rails/wiring.rb               # the Action Cable URL and Turbo's verifier key
lib/cabby/rails/helper.rb               # cabby_signed_stream_name, the token meta tags
lib/cabby/rails/broadcast_options.rb    # to_others: / exclude_socket: on Action Cable's broadcasts
lib/cabby/rails/socket_id.rb            # middleware: X-Socket-ID is the current session id
lib/cabby/rails/rpc.rb                  # the Rack app mounted at /_cabby (routing, auth, JSON)
lib/cabby/rails/rpc/{connect,command,disconnect}.rb   # one handler per call, on rpc/handler.rb
lib/cabby/rails/rpc/server.rb           # what a connection sees as its server (see section 3)
lib/cabby/rails/rpc/socket.rb           # collects transmissions, carries the request env
lib/cabby/rails/rpc/rack_env.rb         # the Rack env from env.url and env.headers, the session
lib/cabby/rails/rpc/channel_streams.rb  # records stops of streams started in earlier calls
lib/cabby/rails/rpc/compat.rb           # every Action Cable internal the bridge touches
lib/cabby/rails/rpc/{metadata,log_tags}.rb
lib/cabby/rails/serializer.rb           # the one JSON form of identifiers and state
lib/cabby/rails/identifiers.rb          # identifiers <-> string
lib/cabby/rails/state.rb                # cstate / istate accessors for connections and channels
lib/cabby/broadcast.rb                  # the broadcast JSON, choosing a broadcaster
lib/cabby/broadcast/{http,postgres,redisx,redis,nats,redis_connection}.rb
lib/cabby/errors.rb                     # Cabby::ConfigurationError, Cabby::BroadcastError
lib/cabby/rails/remote_connections.rb   # remote_connections.where(...).disconnect
lib/action_cable/subscription_adapter/cabby.rb
lib/cabby/server_binary.rb              # bin/cabby: installs the pinned release from its fixed download
                                        #   addresses (git ls-remote tags for "0.6"), verified (stdlib only)
lib/puma/plugin/cabby.rb                # plugin :cabby, on lib/cabby/puma_server.rb (loaded by Puma only)
lib/generators/cabby/setup/setup_generator.rb (+ templates/cabby.yml.tt, templates/cable.yml, templates/bin/cabby)
test/cabby, test/rails (unit and through the dummy app), test/dummy (a Rails app),
test/generators, test/integration (a real cabby binary), test/support
```

## 3. Bridging to ApplicationCable::Connection and ApplicationCable::Channel

Each RPC call builds a real `ApplicationCable::Connection` and, for commands, the real channel,
runs the app's own code, and reports what it did. Nothing in Action Cable is patched: the
connection is given a server object of the gem's (`Cabby::Rails::RPC::Server`) that answers what
connections and channels ask a server for:

- `pubsub`: a recorder. `subscribe(stream, handler, success)` notes the stream and calls
  `success`, which is what makes a channel send its confirmation; `unsubscribe` notes a stopped
  stream. So `stream_from` and `stream_for` run unchanged and end up in `streams`. A channel
  built for one call does not know the streams it started in earlier calls (its `streams` hash
  is empty), so each channel instance is extended with `stop_stream_from` and
  `stop_all_streams` that call Action Cable's own and then note the stop for the server:
  `stop_stream_from`, `stop_stream_for` and `stop_all_streams` end up in `stopped_streams` and
  `stop_streams`.
- `event_loop` and `worker_pool`: run the block or the method at once, in the calling thread.
- `config`, `logger`, `mutex`: the app's.
- The connection's socket collects every `transmit` (welcome, confirmations, rejections, the
  channel's own messages) as the answer's `transmissions`; it takes the place of the
  connection's `@websocket`.

Per call:

- **connect**: a Rack env from `env.url` and `env.headers` (cookies included, so signed and
  encrypted cookies work; app code runs inside the app's session middleware, so the session
  works), `connect` is run; `reject_unauthorized_connection` answers failure with the
  disconnect message; success answers the serialized identifiers and the welcome message.
- **command**: identifiers are restored, the connection's `cstate` and the channel's `istate`
  are loaded, then `subscribe` runs `subscribed`, `unsubscribe` runs `unsubscribed`, `message`
  runs the action. The answer carries streams, transmissions and state changes.
  **A rejected subscription starts no streams**: the answer is failure with `streams: []` and
  `stop_streams: true`, whatever the channel did before `reject`, and no channel state.
  Commands run inside the connection's command callbacks and its `rescue_from` handlers, as in
  Action Cable. An exception a connection's `rescue_from` handled completes the command, so
  what the handler transmitted reaches the client: a `message` answers success with the
  transmissions, streams and state so far; a `subscribe` answers failure with the
  transmissions, `streams: []` and `stop_streams: true` (the subscription was not confirmed);
  an `unsubscribe` answers success.
- An unknown channel class answers failure with the rejection message, so the client hears
  back (Action Cable only logs it). An unknown action answers failure with Action Cable's
  "Unable to process" message.
- **disconnect**: identifiers and states are restored, each subscription's `unsubscribed` runs,
  then the connection's `disconnect`.
- An exception raised by app code that no handler dealt with answers status `0` with the
  message and is reported through the Rails error reporter; the HTTP status stays `200`.

Identifiers and state share one JSON form: a record is the one-key object
`{"_cabby_gid": "gid://app/Model/1"}` (always `to_global_id.to_s`), everything else is plain
JSON. Only that tag is looked up when reading back; every string stays a string, so a value a
client sent (`self.room = data["room"]`) can never come back as a record. To keep the tag for
records only, dumping a hash that has the key `_cabby_gid` raises `ArgumentError`.

The identifiers string is deterministic: keys sorted at every level, no spaces, nil identifiers
left out, so the same identifiers give the same bytes whatever order they were declared or
assigned in. It has to be: the server keeps the string `/connect` answered and matches it byte
for byte, and `ActionCable.server.remote_connections.where(current_user: user).disconnect`
builds the string for `user` on its own (`Identifiers.encode`). Restored records are looked up
when first read, not on every call.

State lives on the server between calls, so a channel instance does not outlive a call:
values to keep are declared (`state_attr_accessor :room_id` on a channel for `istate`, on the
connection for `cstate`). Periodic timers (`periodically`) need a long-lived process and are
not run; the gem warns once per channel class that declares one.

## 4. Broadcasting

Checked against `broadcast.rs`, `common.rs` and `common/json.rs` (cabby-core), `node/app.rs`,
`postgres/{broadcast,schema,mod}.rs`, `redis/streamer.rs`, `nats.rs` and `cli/options.rs`.

**One JSON for every broadcaster.** The server parses each payload the same way
(`pub_sub_message_from_json`), whichever broadcaster it came through:

- a message: `{"stream": name, "data": string, "meta": {...}}`. `data` is a string; the server
  sends it to clients as the message, parsed as JSON when it is JSON. `meta` takes
  `exclude_socket` (a session id: that client is skipped) and `transient` (kept out of the
  stream's history); `broadcast_type` is the server's own (presence).
- a batch: a JSON array of messages (accepted by every broadcaster).
- a remote command: `{"command": "disconnect", "payload": {"identifier": string, "reconnect":
  bool}}`. The server closes the sessions whose identifiers string is exactly `identifier`.

`Cabby.broadcast(stream, data, exclude_socket:, transient:)` builds a message (`data`: a String
as it is, anything else encoded once with `ActiveSupport::JSON`, as Action Cable encodes it);
`Cabby.broadcast_batch([...])` sends an array; `Cabby.disconnect(identifiers, reconnect:)` the
command. Inside an RPC call, `Cabby::Rails.current_sid` is the session id (from the call's
metadata) and is cleared after it, so `exclude_socket: Cabby::Rails.current_sid` skips the
sender. During an HTTP request it is the `X-Socket-ID` header, set by a Rack middleware the
Railtie appends to the app's stack (a middleware rather than a controller concern, so Rack
endpoints and API controllers see it too; the mounted RPC endpoint sets its own value inside).
Both are `ActiveSupport::IsolatedExecutionState`, put back when the block ends.

`to_others: true` and `exclude_socket:` on `ActionCable.server.broadcast` and on a channel's
`broadcast_to` (class and instance) are prepended to Action Cable for every adapter. They wrap
Action Cable's own method in `Cabby::Rails.broadcasting_to_others(socket_id:)`, which the adapter
reads when it builds the message, so broadcasts that pass through code taking no such options
(Turbo's `broadcast_*_to`) are excluded by the same block. Jobs do not carry the session id.

`ActionCable::SubscriptionAdapter::Cabby` (`adapter: cabby` in `config/cable.yml`) sends
`broadcast(channel, payload)` through `Cabby.broadcast` (the payload is already encoded by Action
Cable, so it goes as it is); `subscribe` only confirms and `unsubscribe` and `shutdown` do
nothing, since the server holds the subscriptions. With the adapter set, the app's Action Cable
server is given a `remote_connections` of the gem's (an extension of that one server object):
`where(...).disconnect(reconnect:)` sends the disconnect command with `Identifiers.encode` of
the given identifiers, the string `/connect` answered. As in Action Cable, `where` needs every
identifier the connection declares, `nil` given explicitly (`where(current_user: user, tenant:
nil)`), and raises Action Cable's `InvalidIdentifiersError` otherwise (in Rails 8.0 and 8.1 it
carries no message): a partial set would encode a string the server has no session for, and
the disconnect would silently do nothing. This subclasses Action Cable's `RemoteConnections`
and `RemoteConnection`, overriding only `disconnect`, and reads the identifiers from the
instance variables Action Cable sets; all of it is the same in Rails 8.0 and 8.1.

**Broadcasters** (`broadcast_adapter`, named as the server's `--broadcast_adapter` values, so a
shared `CABBY_BROADCAST_ADAPTER` list means the same on both sides; the gem uses the first
entry):

- **http** (default): `POST <broadcast_url>`, `Content-Type: application/json`, `Authorization:
  Bearer <broadcast key>` when there is a key, none otherwise. The server answers `201`; `401` a
  wrong key, `413` a body over its 1 MB default, `422` another method, `501` a payload it could
  not hand on. The key is the explicit `broadcast_key` (`CABBY_BROADCAST_KEY`, `none` turns it
  off as on the server), or hex HMAC-SHA256(secret, "broadcast-cable"). The default
  `broadcast_url` follows the server: `http://localhost:8080/_broadcast` when a broadcast key or
  an application secret is configured (the server then serves broadcasts on its main port), and
  `http://localhost:8090/_broadcast` when neither is (also when the key is `none`). An explicit
  `CABBY_BROADCAST_URL` or `broadcast_url` always wins. `Net::HTTP` only: up to 4 kept-alive
  connections shared by threads, open timeout 2 s and read timeout 5 s
  (`CABBY_BROADCAST_OPEN_TIMEOUT`, `CABBY_BROADCAST_READ_TIMEOUT`), one retry when a kept-alive
  connection turns out closed, none after a timeout; a disconnect command answered with 503
  (Cabby's answer to a disconnect command it delivered but could not keep, safe to send again)
  goes once more after a `Retry-After`, at most 1 s, or 0.25 s without one (`HTTP#disconnect`,
  which `Cabby.disconnect` calls on a broadcaster that has it), and no other broadcast is sent
  again after a 503; a refusal raises `Cabby::BroadcastError` with the status and the first 200 bytes of the body, never the key.
- **postgres**: `INSERT INTO "<schema>"."<prefix>broadcasts" (payload) VALUES ($1)` through
  `ActiveRecord::Base.with_connection`, so inside a transaction it is that transaction's
  connection and the server sees the row only if it commits (the table's statement trigger
  notifies `<channel>_in`; the server claims and deletes the rows). Schema `public`, prefix
  `cabby_` (`CABBY_POSTGRES_SCHEMA`, `CABBY_POSTGRES_TABLE_PREFIX`), checked against the server's
  rule (`^[A-Za-z_][A-Za-z0-9_]*$`, schema at most 63 bytes, prefix at most 37 or empty). The
  server creates the table (`--postgres_auto_migrate`, on by default). Active Record is loaded
  only for this broadcaster; without it, or on a connection that is not PostgreSQL, a
  `Cabby::ConfigurationError` says what is missing.
- **redisx**: `XADD <stream> * payload <json>` on the server's stream (`CABBY_REDISX_STREAM`,
  default: the server's own name, `Cabby::Config::SERVER_BROADCAST_NAME`), read by the server's consumer group `bx`, which it creates at the end
  of the stream (`$`), so entries added before the server first starts are not read. The form
  the server recommends for Redis.
- **redis**: `PUBLISH <channel> <json>` (`CABBY_REDIS_CHANNEL`, default: the server's name). The
  server keeps this form for existing setups and delivers it live only, without history.
- **nats**: `PUBLISH <subject> <json>`, flushed (`CABBY_NATS_SERVERS`, default
  `nats://127.0.0.1:4222`; `CABBY_NATS_CHANNEL`, default: the server's name).
- Redis takes `CABBY_REDIS_URL`, then `REDIS_URL`, default `redis://localhost:6379`. The client
  gem is the app's (redis-client, or redis; nats-pure for NATS) and is loaded only for the
  broadcaster in use; a missing one is a `Cabby::ConfigurationError` naming the gem to add.

## 5. Configuration, signed streams, Turbo, generator

**Configuration.** `config/cabby.yml` holds a section per environment (ERB evaluated, aliases
allowed, a `shared` section merged in, as `config_for` does), read by the Railtie before the
app's initializers. Then `CABBY_*` variables, then `Cabby.configure`, each over the one before;
a blank variable counts as unset so the file below it applies (except the table prefix, where
an empty value means no prefix). A key the gem does not know raises `Cabby::ConfigurationError`
naming it and the known ones. Every setting, its variable and its default are in the README;
the variables are the server's where the server has one (`CABBY_STREAMS_SECRET`,
`CABBY_TURBO_STREAMS_SECRET`, `CABBY_TURBO_STREAMS`, `CABBY_REDIS_URL`, ...). `url`
(`CABBY_URL`) is the browsers' WebSocket URL: with `adapter: cabby` and no
`config.action_cable.url` of the app's, the Railtie sets it on Action Cable's server config, so
`action_cable_meta_tag` and Turbo point at the server.

**Signed streams** (checked against `cabby-core/src/streams.rs`, `cli/options.rs` and
`cli/runner.rs`). The server routes the channel `$pubsub` (its `streams.pubsub_channel` setting) to its
own streams controller: an identifier `{"channel": "$pubsub", "signed_stream_name": s}` is
confirmed by the server alone, with no RPC call, when `s` verifies; `{"stream_name": n}` only
with `--public_streams`. The key is `--streams_secret`, else the application secret; with
neither, or with `--streams_secret=none`, signed streams are rejected. A signed name is
`Base64(JSON(name)) + "--" + hex(HMAC-SHA256(key, Base64 part))`, and it must decode to a JSON
string. `Cabby.sign_stream` uses `streams_secret`, else `secret`, and raises
`ConfigurationError` without either (or with `streams_secret: none`);
`Cabby.verify_stream` returns the name or nil; `cabby_signed_stream_name` is the view helper.
The output equals `ActiveSupport::MessageVerifier.new(key, digest: "SHA256", serializer:
JSON).generate(name)`.

**Turbo.** With no setup, `turbo_stream_from` subscriptions go through RPC to the app's
`Turbo::StreamsChannel`, which verifies the name with Turbo's key and streams from it; broadcasts
go through the adapter. With `--turbo_streams`, the server routes `Turbo::StreamsChannel` to its
own controller, verifying with `--turbo_streams_secret`, else the streams key (`--streams_secret`,
else the application secret); the route exists only when one of them gives a key.
`--turbo_streams_secret=none` keeps the route without a key, so every name is rejected (Cabby
0.6; no fallback to the streams key). The gem matches that order (`turbo_streams_secret`,
`streams_secret`, `secret`, a `none` ending it with no key) and sets it as
`config.turbo.signed_stream_verifier_key` in an `after_initialize` registered when the gem
loads, which runs before Turbo's own `after_initialize` reads that option. It leaves a key the
app set in `config.turbo` alone, and does nothing with `turbo_streams: false` or without Turbo.
The server then confirms Turbo subscriptions itself; a name signed with another key is rejected
by the server, not passed on to the app.

`turbo_stream_from` takes `since:` (`true` for the time of the render, `false`, a `Time` or unix
seconds; by default the `turbo_streams_since` setting, off) and renders it as the element's
`since` attribute in whole seconds, floored, for the browser client's element to ask the
server for the broadcasts made since then. `Cabby::Rails::TurboStreamSince` is prepended to
`Turbo::StreamsHelper` in an `after_initialize`, only when turbo-rails is loaded: Turbo's helpers
reach views through each controller's helper module, ahead of Action View's own, so a helper of
the gem's would not be the one called; prepending to Turbo's module covers every view, mailer
and helper test, and Turbo loads its helpers once, so the prepend is never lost to a reload.
Without `since` the call goes to Turbo's method with the same arguments, so the tag is the same.

**Generator.** `bin/rails g cabby:setup` writes `config/cabby.yml` (secrets through
`ENV.fetch("CABBY_SECRET") { credentials }`, never a literal, and with Turbo
`turbo_streams_secret` the same way from `CABBY_TURBO_STREAMS_SECRET`; an existing file is kept), sets
`adapter: cabby` in `config/cable.yml` for development and production line by line (comments,
anchors and other sections kept; the replaced adapter's own settings in those two sections
commented out under a note, since the cabby adapter reads none of them; after a `<<:` merge key
when the section has no adapter of its own; the result is parsed and checked, and a file of another shape is left as it is with a line
saying what to change), creates `config/cable.yml` when there is none, mounts `/_cabby` in
`config/routes.rb` once, and prints the matching command: `cabby
--rpc_host=http://localhost:3000/_cabby`, with `--turbo_streams` when Turbo is loaded. The
command holds no key, where a process list would show it: the server reads `CABBY_SECRET` and
`CABBY_TURBO_STREAMS_SECRET` from its environment, and the Puma plugin gives the server it starts
the app's keys there (`Cabby::Config#server_env`), so keys kept in the credentials reach it.
Turbo gets a key of its own because with the secret's a Turbo Streams name is also a `$pubsub`
signed name, which gives presence on its stream (Cabby 0.6 warns at startup); the Docker Compose
snippet gives both variables to the app and the server alike, and a test checks that every setup
agrees with the file.

`bin/rails g cabby:client` writes `app/javascript/cabby.js` (the `@cabby/web` client on the URL
the layout renders, with `refreshToken` when a layout renders a token, and `startTurboStreams`
with Turbo), imports it before every other import of `app/javascript/application.js` (imports are
evaluated in order, each with what it imports, so the module runs before turbo-rails whatever
comes first) and pins `@cabby/web`, `@cabby/web/turbo` and `cabby`. It checks every file before
changing any: a missing `application.js`, a missing `@hotwired/turbo-rails` import, an
`import "cabby"` that is not the first, or a `cabby.js` with other content leaves the app as it
was and prints the steps instead. It reads the layouts and helpers for the meta tags the module
reads, and when it finds no URL tag it prints a hint to add `action_cable_meta_tag`.

**Instrumentation.** Each RPC call is an `ActiveSupport::Notifications` event `rpc.cabby` with
`call` (`connect`, `command`, `disconnect`) and `sid`.

## 6. Tests

Minitest, `bundle exec rake` (tests, then RuboCop), on Rails 8.0 and 8.1 (`gemfiles/`).
Unit tests for the config, secrets, the serializer, identifiers and state, signed streams, the
wiring and each broadcaster (HTTP against a stub server; PostgreSQL, Redis and NATS against
throwaway servers); the bridge through a dummy Rails app's routes; the generator against
temporary app trees; and end-to-end tests that put a real `cabby` (`CABBY_BIN`) in front of the
dummy app served by Puma and drive WebSocket clients through connect, subscribe, perform,
reject, disconnect, every broadcaster, remote disconnects, signed streams and Turbo. Each test
that needs a binary or a service skips with a message when it is missing; child processes are
stopped on every exit path, ports are free ports, and copies of the suite can run at once.
Ruby 3.2+.
