# Turbo and the browser client

## Turbo Streams

`turbo_stream_from` and Turbo's broadcasts work with no change: subscriptions go to the app's
`Turbo::StreamsChannel`, broadcasts through `adapter: cabby`.

With a secret configured, the gem gives Turbo the key the server's `--turbo_streams` verifies
with (`turbo_streams_secret`, else `streams_secret`, else `secret`). Run the server with
`--turbo_streams` (the generator adds it when Turbo is loaded) and Cabby confirms Turbo
subscriptions itself, with no call to the app.

Turbo gets a key of its own: the same `CABBY_TURBO_STREAMS_SECRET` for the app (the gem reads
it, and `config/cabby.yml` from `cabby:setup` names it) and the server (it reads it too, from
its environment). With the secret's key a Turbo Streams name is also a `$pubsub` signed name,
which gives its viewer the stream's presence, and the server logs at startup:

```text
WRN Turbo Streams signed names are also accepted by $pubsub (the same key verifies them), where they give presence on their stream; set --turbo_streams_secret to a key of its own
```

An app set up before cabby-rails 0.5.2 has no such key and keeps working; to switch, give the app
and the server the same new `CABBY_TURBO_STREAMS_SECRET` where they get `CABBY_SECRET`. Pages
rendered before the switch subscribe again once reloaded.

| The app | Then |
|---|---|
| Sets `config.turbo.signed_stream_verifier_key` itself | The gem keeps it: give the server that key with `--turbo_streams_secret`, or run it without `--turbo_streams` |
| Sets `Turbo.signed_stream_verifier_key` after boot | The server's key no longer matches and Cabby rejects those subscriptions |
| Wants Turbo's key left alone | `turbo_streams: false` in `config/cabby.yml` (then run the server without `--turbo_streams`, or with `--turbo_streams_secret` set to Turbo's key) |

Turbo keeps its own client unless the app runs `bin/rails g cabby:client` (below); it needs
`action_cable_meta_tag` (or `action_cable_with_jwt_meta_tag`) in the layout to find the server.

### `turbo_stream_from` on `@cabby/web`

`bin/rails g cabby:client` writes `app/javascript/cabby.js`, which creates the client and calls
`startTurboStreams` (from `@cabby/web/turbo`), and makes `import "cabby"` the first import of
`app/javascript/application.js`, before `@hotwired/turbo-rails`. The elements `turbo_stream_from`
renders then subscribe on that client:

| | Turbo's own connection | After `cabby:client` |
|---|---|---|
| The WebSocket Turbo Streams use | Turbo's own, on the base protocol (`actioncable-v1-json`) | the client's, the page's only one, on the extended protocol (`actioncable-v1-ext-json`) |
| Turbo Stream actions broadcast during a dropped connection | not applied after the reconnect | applied once after the reconnect (the server needs a broker) |
| `to_others: true` / `Cabby::Rails.broadcasting_to_others` around a Turbo broadcast made in a request | still reaches the page that made the request | leaves that page out |
| The same, in a job | reaches everyone | reaches everyone |

`startTurboStreams` must run before `@hotwired/turbo-rails` is evaluated: imports run before the
importing module's own code, so the call lives in its own module, imported first. turbo-rails
then keeps this element and opens no connection. A `startTurboStreams` call next to
`import "@hotwired/turbo-rails"` comes too late.

The generator:

- pins `@cabby/web`, `@cabby/web/turbo` (with Turbo) and `cabby` in `config/importmap.rb`;
- puts `import "cabby"` before every other import of `application.js`, so the module runs before
  them all;
- reads the layouts and helpers: with `action_cable_with_jwt_meta_tag` or `cabby_token_meta_tag`
  the client gets `refreshToken: tokenFromPage()` ([Tokens](#tokens)); with no
  `action_cable_meta_tag` (or `action_cable_with_jwt_meta_tag`) found it prints a hint to add one,
  as the client otherwise connects to `/cable` on the app's own host;
- without turbo-rails (or with `--skip-turbo`) writes the client alone;
- changes no file when `application.js` is missing, does not import `@hotwired/turbo-rails`,
  imports `cabby` after something else, or `cabby.js` exists with other content: it prints why
  and the steps to take by hand;
- with a JavaScript bundler (no `config/importmap.rb`), prints the `npm install` command and the
  module to write, imported as `import "./cabby"`;
- changes nothing when run again.

### `since`: the broadcasts made before the page subscribed

After `cabby:client`, `turbo_stream_from` can render `since` (whole unix seconds, floored): the
element's first subscribe asks the server for what was broadcast to its stream since then, so a
broadcast made between the render and the subscribe is applied, once. The attribute is for the
browser client's element.

| Write | Renders |
|---|---|
| `turbo_streams_since: true` in `config/cabby.yml` (or `CABBY_TURBO_STREAMS_SINCE=true`) | `since` = the time of the render on every `turbo_stream_from`; off by default |
| `turbo_stream_from @room, since: true` | the time of the render, whatever the setting |
| `turbo_stream_from @room, since: false` | no `since`, whatever the setting |
| `turbo_stream_from @room, since: @loaded_at` | a `Time` or unix seconds of the app's own |

Without `since` the tag is turbo-rails' own. Before turning the setting on:

- The server needs a broker (`--broker=memory`, or the SQLite, Redis, NATS or PostgreSQL one).
  Without one each page load ends with `cabby:history` `{ ok: false, initial: true }` and a
  server warning per subscribe ([troubleshooting.md](troubleshooting.md)); live broadcasts still
  arrive.
- Keep `turbo_stream_from` outside `cache` blocks: a cached tag keeps the `since` of the time the
  fragment was rendered.
- The app's clock and the server's are compared: keep both on NTP (a clock ahead of the server's
  loses the broadcasts of the difference).
- Whole seconds repeat the broadcasts of the render's second: Turbo drops a repeated `append` or
  `prepend` whose element id is already in the target (`dom_id` partials), other actions may
  apply twice. The client's README lists the rest:
  <https://github.com/cabbyhq/cabby-web/blob/v0.6.0/README.md#server-rendered-pages-since>.

A Turbo Drive visit between pages with the same stream gets the broadcasts made while the next
page was on its way. Each element dispatches `cabby:history` (it bubbles) with `detail`
`{ ok, initial }`; `initial: true` is the answer to the `since` request. React without a loop:

```js
document.addEventListener("cabby:history", ({ detail }) => {
  if (!detail.ok && !detail.initial) location.reload();   // a failed catch-up after a reconnect only
});
```

A failed `initial` request fails again after a reload (no broker): fetch the page and replace the
list instead, as the README shows.

## `@cabby/web`

The gem carries Cabby's browser client, `@cabby/web` 0.6.0, as assets
(`app/assets/javascripts/cabby-web.min.js`, `cabby-web-turbo.min.js`, plus optional
`cabby-web-msgpack.min.js`, `cabby-web-protobuf.min.js` and `cabby-web-long-polling.min.js`;
their first lines name the version). With import maps, `bin/rails g cabby:setup` pins it, and there is nothing to
install. An app with a JavaScript bundler installs it with the `npm install` command the
generators print. `@rails/actioncable` keeps working too.

One client per page: after `bin/rails g cabby:client`, import it from `cabby` rather than calling
`createClient` again, which would open a second connection.

```erb
<%= action_cable_meta_tag %>
```

```js
import { cabby } from "cabby";                       // app/javascript/cabby.js, from cabby:client

const chat = cabby.channel("ChatChannel", { room: "lobby" });

chat.on("message", (data) => console.log(data));
chat.on("presence", ({ type, id, info }) => console.log(type, id, info));   // join and leave
await chat.ready();                                                         // confirmed
chat.perform("speak", { text: "hi" });
chat.whisper({ typing: true });
const { total, records } = await chat.presence.info();                      // the members
```

| Need | Client code |
|---|---|
| A signed stream ([broadcasting.md](broadcasting.md)) | `cabby.signedStream(name)` |
| A Turbo stream name | `cabby.turboStream(signed)` |
| Rejected subscriptions | `chat.on("reject", ...)` |
| Connection state | `cabby.on("connect", ({ restored }) => ...)`, `cabby.on("disconnect", ({ reason, willReconnect }) => ...)` |
| Messages missed during a short disconnect | Nothing in the page; the server needs a broker (`--broker=memory`); `chat.on("history", ({ ok }) => ...)` says whether it worked |
| Binary WebSocket frames | Pin `@cabby/web/msgpack` (`cabby-web-msgpack.min.js`) or `@cabby/web/protobuf` (`cabby-web-protobuf.min.js`) and pass `codec: msgpackCodec()` or `codec: protobufCodec()` |
| HTTP long-polling fallback | Enable `--poll` on the server, pin `@cabby/web/long-polling` (`cabby-web-long-polling.min.js`), and pass `fallback: longPolling("/lp")` |

### Tokens

With `action_cable_with_jwt_meta_tag` the URL already carries the token. Or pass it as the
`token` option (the client sends it as a WebSocket subprotocol, which wins over a `jid` in the
URL):

```js
const token = document.querySelector('meta[name="cabby-token"]')?.content;
const cabby = createClient(url, { token });
```

To get a new token when the server answers `token_expired`, give the client `refreshToken`:
`tokenFromPage()` loads the current page again in the background (with its cookies, not from
the cache) and reads the new token from its `cabby-token` meta tag, else from the `jid` in its
`action-cable-url` meta tag.

```js
import { createClient, tokenFromPage } from "@cabby/web";

const cabby = createClient(url, { refreshToken: tokenFromPage() });          // token in the URL
const other = createClient(url, { token, refreshToken: tokenFromPage() });   // token in a meta tag
```

- `tokenFromPage({ url, param })`: another page to load, and the query parameter when the app
  changed `jwt_param`.
- `token` may also be a function returning a token or a promise of one, called before each
  connection attempt; it is asked again after `token_expired` too.
- With neither, the client stays closed after `token_expired`.

### `X-Socket-ID`, for `to_others: true`

`cabby.sessionId` is the session id `to_others:` and `exclude_socket:` skip. It is set once the
client is connected and can change after a reconnect. `startTurboStreams` sends it with Turbo's
requests; the page's own `fetch` calls read it for each request:

```js
fetch("/messages", { method: "POST", headers: { "X-Socket-ID": cabby.sessionId ?? "" }, body });
```

The id names this client's connection, so what is skipped is this client's own subscriptions,
`turbo_stream_from` tags included once they run on the client (`cabby:client`). Without it they
subscribe through Turbo's own connection, which has no id to send: a Turbo broadcast still reaches
the page that made the request there.
