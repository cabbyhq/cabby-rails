# Troubleshooting

Two logs: the Rails log (`log/development.log`, lines of RPC calls tagged `[sid=...]`) and the
server's (Puma's output with `plugin :cabby`, else wherever `cabby` runs). Lines marked `DBG`
need the server's `--debug`. What the client receives is what `scripts/watch.mjs` prints.

## Connecting

### Closed with `Auth Error`, no welcome: secrets differ

```cabby-log
ERR WebSocket session failed ... error="failed to authenticate, cause: rpc error: ... http returned 401"
```

The server's `--secret` (or `--http_rpc_secret`) does not match the app's. Give both the same
`CABBY_SECRET`, from the same shell or the same secrets file. A padded value is another key:
the gem strips spaces and a trailing carriage return (an env file with Windows line endings)
from a `CABBY_*` value, and the server takes the value as it is. With `plugin :cabby`, a key
changed in the credentials reaches the server once Puma stops and starts again, not after
`bin/rails restart`. Outside development and test, an
app with no secret at all refuses every call, and says so at boot and at each call:

```rails-log
Cabby: no CABBY_SECRET or CABBY_HTTP_RPC_SECRET is configured, so the RPC endpoint refuses every call outside development and test. Give the app and the cabby server the same secret.
```

### Closed with `Auth Error`, no welcome: the server cannot reach the app

```cabby-log
ERR WebSocket session failed ... connect: connection refused)"
```

Check `--rpc_host` (`CABBY_RPC_HOST`) from where the server runs: inside a container,
`localhost` is the container itself. The app must mount `Cabby::Rails::RPC` at that path.

### `"reason":"unauthorized"`, closed with `Auth Failed`

```text
{"type":"disconnect","reason":"unauthorized","reconnect":false}
```

The app's `connect` rejected the client:

```rails-log
An unauthorized connection attempt was rejected
```

Cookies reach `connect` only when the browser sends them to the server's host, and only the
`Cookie` header is forwarded unless the server lists more (`--headers`):
[identification.md](identification.md). Without that Rails line, the client sent a token signed
with another key, or the server runs with `--enforce_jwt` and the client sent no token.

### `"reason":"token_expired"`

The token is older than `jwt_ttl`. A page open longer than that needs a new token on reconnect:
`refreshToken` in [frontend.md](frontend.md).

## Subscribing

### `reject_subscription` for an app channel

```rails-log
Subscription class not found: "NoSuchChannel"
```

The `channel` in the identifier is not a channel class of the app. Without that line, the
channel's `subscribed` called `reject`.

### `reject_subscription` for Turbo or a signed stream

```cabby-log
DBG subscription failed ... error="verification failed"
```

The name was signed with another key than the server's. For a signed stream: the app's
`streams_secret` / `secret` and the server's `--streams_secret` / `--secret` differ. For Turbo
with `--turbo_streams`: the app and the server see different `CABBY_TURBO_STREAMS_SECRET` values
(or only one of them has it), or see the key table in [frontend.md](frontend.md).

### No confirmation and no rejection

The channel raised. The Rails log has the exception:

```rails-log
Cabby RPC: <exception class>: <message>
```

A `Cabby::CompatibilityError` there comes from the runtime checks: [channels.md](channels.md).

## Actions and state

| Symptom | Rails log | Fix |
|---|---|---|
| An action does nothing | `Unable to process ChatChannel#speak` | The method is not a public action of the channel |
| A value set in `subscribed` is `nil` in an action | `NoMethodError` in a `Cabby RPC:` line, or nothing | `state_attr_accessor` ([channels.md](channels.md)) |
| A `periodically` timer never fires | the line below | A job ([channels.md](channels.md)) |

```rails-log
Cabby: TickerChannel: `periodically` timers do not run: a channel instance lasts one RPC call. Use a job instead.
```

## Broadcasting

### `Cabby::BroadcastError`, HTTP 401

```rails-log
Cabby refused the broadcast: HTTP 401: ...
```

The broadcast key differs: the process that broadcast (a `bin/rails runner`, a job worker)
has another `CABBY_SECRET` than the server, or none.

### `Cabby::BroadcastError`, connection refused or HTTP 404

```rails-log
Cabby broadcast to http://localhost:8090/_broadcast failed: Failed to open TCP connection to localhost:8090 ...
```

```rails-log
Cabby refused the broadcast: HTTP 404: 404 page not found
```

The app and the server disagree on the port. Port 8090 is the gem's default when the process
has no secret; 404 on 8080 means the server has no secret. Give both the same secret, or set
`broadcast_url` to the address the server's startup line names:

```cabby-log
INF Accept broadcast requests at http://localhost:8080/_broadcast (authorization required)
```

The server not running at all gives the same `failed:` line.

### Accepted, but no client receives it

- The stream name differs from the one the client subscribed to (`stream_from`, the name inside
  a signed stream).
- The app's `broadcast_adapter` and the server's `--broadcast_adapter` differ.
- `to_others:` or `exclude_socket:` skipped the only client watching.

### `to_others: true`, and the page that made the request still gets the Turbo broadcast

- The page's `turbo_stream_from` tags run on Turbo's own connection, which sends no session id:
  run `bin/rails g cabby:client` ([frontend.md](frontend.md)). In the browser's network panel, the
  page then has one WebSocket, on `actioncable-v1-ext-json`, and Turbo's requests carry
  `X-Socket-ID`.
- `app/javascript/cabby.js` is not the first import of `application.js`, so turbo-rails defined
  the element first: the console shows the error `startTurboStreams` throws, and the page has a
  second WebSocket, on `actioncable-v1-json`.
- The broadcast is made in a job (`broadcast_*_later_to`, `broadcasts_to`): jobs do not carry the
  session id ([broadcasting.md](broadcasting.md)).

### A warning for each Turbo subscribe, and `cabby:history` `{ ok: false, initial: true }`

```cabby-log
WRN couldn't retrieve history ... identifier=... error=...
```

The error is `"history not supported"`. `turbo_streams_since` (or `since:` on `turbo_stream_from`) is on and the server has no broker:
each first subscribe asks for history the server cannot keep. Start the server with a broker
(`--broker=memory`, for example) or turn the setting off ([frontend.md](frontend.md)). Live
broadcasts are not affected.

### `Cabby::ConfigurationError` at boot or at the first broadcast

| Message starts with | Fix |
|---|---|
| `config/cabby.yml: unknown setting` | A misspelled key: the message lists the known ones |
| `the redisx broadcaster needs the` | Add the gem it names to the Gemfile |
| `the postgres broadcaster needs a PostgreSQL connection` | `postgres` needs Active Record on PostgreSQL |
| `generating tokens needs jwt_secret or secret` | A secret where tokens are made (the tests too: [testing.md](testing.md)) |
| `signing stream names needs streams_secret or secret` | The same, for `Cabby.sign_stream` |

## Presence and whispers

- No presence events: the server needs a broker ([channels.md](channels.md)).
- Whispers do not reach the others: the sending subscription has no `whisper: true` stream, or
  the receiving one does not take whispers on that stream (it needs `whisper: true` too).

  ```cabby-log
  DBG whisper stream not found
  ```

## The server in development

| Where | Line | Meaning |
|---|---|---|
| Puma's output | `* Cabby started (pid 123): bin/cabby ...` | `plugin :cabby` started it |
| Puma's output | `* Cabby is running (pid 123)` | After a restart, the server kept running |
| Puma's output | `! Cabby exited (...)` | The server stopped on its own: its own lines just above say why (a port in use, a bad flag) |
| Puma's output | `! Cabby did not start (...)` | The command could not run |
| `bin/cabby` | `bin/cabby: there is no prebuilt Cabby server for ...` | Install the server another way and run `cabby` |
| `bin/cabby` | `bin/cabby: could not download ...` | The first run needs the network (or the mirror in `CABBY_RELEASES_URL`) |
| Server | `ERR failed to connect to Redis` | The command lacks `--broadcast_adapter=http`, so the server also reads Redis |
| Server | `ERR failed to connect to Redis ... error="invalid peer certificate: ..."` | Cabby checks the certificate of a `rediss://` server: give its CA with `--redis_tls_ca_cert_path`, or `--redis_tls_verify=false` |
| Server | `WRN Turbo Streams signed names are also accepted by $pubsub ...` | Turbo Streams names are signed with the secret: give Turbo a key of its own ([frontend.md](frontend.md)) |
