# dwp-api (Haskell)

A rewrite of `live/dwp-api` (Python), built on effectful
for the effects, scotty for HTTP, net-mqtt for the link to the bot. It serves
the same API that `API.md` describes (`/public`, `/app`, `/backend`, and the
`dwp/api/*` and `dwp/bot/*` topics), so the apps, the web and the bot don't change
when it replaces the Python server.

It isn't deployed. The Python server stays the live one until this one has the
whole API and has passed the same checks.

## Layout

Each part of the API has a pure module (`API.*`: its shapes, and the checks
on what comes in, with the Python server's refusals word for word) and a
store module (`Store.*`: its SQL, on the Python server's tables).

| Module | What it holds |
| --- | --- |
| `API.Types` | Who a device is, a refusal, and the live feed's shapes |
| `API.Units` | What the plain numbers mean: `Timestamp` (epoch seconds), `Latitude`, `Longitude`, `Speed` |
| `API.Time` | ISO times as the database keeps them, and Hawaiʻi days |
| `API.Check` | Reading a JSON body field by field, as the Python server did |
| `API.Signed` | Ed25519 check of a signed `/app` POST, and the device id (person) from its key |
| `API.Events`, `API.Uploads`, `API.Exports`, `API.Health`, `API.Push`, `API.Live` | Each part's requests, checks and rows |
| `API.State` | The device's state on every `/app` reply |
| `API.Bus` | Messages to the bot and its commands |
| `API.Handler` | The scotty app: every route, written against the effects only |
| `API.Stream` | `/public/live/stream`, Server-Sent Events from the feed (WAI middleware) |
| `API.Limit` | The signed calls' rate limit: 60 a minute per address |
| `FX.Store` | The data, as one effect |
| `FX.Live` | The live feed as an effect: apply a batch, read the board, wait for change |
| `Live.Feed` | The live feed itself, pure: sessions, edges, the board, near, ETA |
| `Live.Effects` | The feed's observers, off the request path: the bot's posts, the went, the log |
| `FX.Bus` | Messages to the bot (`dwp/api/*`) |
| `FX.Clock` | The time, so tests can fix it |
| `FX.Wake` | Waking the push sender when something it sends about changes |
| `Push.Notice` | Notifications, pure: what's due, who hears it, what it says |
| `Push.Loop` | The push sender: send what's due, mark it, drop gone tokens, tell finished exports |
| `Push.Senders`, `Push.Http`, `Push.Jwt`, `Push.Keys`, `Push.Replies` | APNs (ES256 JWT) and FCM (OAuth from a service account) over HTTP/2 |
| `Store.Db`, `Store.Schema` | The SQLite connection, transactions, and the Python server's schema |
| `Store.SQLite` | `FX.Store` on SQLite |
| `Store.Events`, `Store.Uploads`, `Store.Exports`, `Store.Health`, `Store.Push`, `Store.Live`, `Store.State`, `Store.Commands` | Each part's SQL |
| `Bus.Commands` | A `dwp/bot/*` command: apply it, send the new state, then the result |
| `Bus.MQTT` | The net-mqtt link: QoS 1, a persistent session, reconnects |
| `Bus.Outbox` | The durable outbox (`mqtt_outbox`): a message stays until the broker has it |
| `Config` | Settings from the environment (the same names as the hm module's) |
| `app/Main.hs` | Wires the interpreters and runs both listeners, the observers, the push sender and the link |

`Api es = (Store :> es, Live :> es, Bus :> es, Clock :> es, IOE :> es)` is all
the handler knows. Main runs it with `runStoreSQLite`, `runLiveSTM`,
`runBusQueue` and `runClockIO`. The tests run the same app on an in-memory
database, with a fixed clock and a bus that keeps what was sent.

## Tests

`cabal test` runs hspec:

- **JSON shapes**: what the apps and the bot read, and the checks on what
  they send.
- **Signed calls**: the Python server's own test vectors, so a device's id and
  signatures match.
- **Live feed**: sessions, edges, the board, escorts, near, ETA and guest names.
- **HTTP handler**: each surface through `Network.Wai.Test`, with signed POSTs.
- **Bot commands**: apply, state then result, and refusals.
- **Run events in SQLite**: the cases of `live/test_run_events.py`.

CI: `.github/workflows/haskell-api.yml`, on changes under `api/`.

## Running it beside the Python server

`services.dwp-api-hs` (live/dwp-api-hs.nix) runs it on 127.0.0.1:8494 on
its own copy of the log, taken at each start, with no MQTT and no push
keys: two servers on one log would both add wents, push and talk to the
bot. Compare the two, then switch haproxy over (and point dwp-api's
settings at this one) only when that's decided.
