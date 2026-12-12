# dwp-api (Haskell)

A rewrite of `live/dwp-api` (Python), built on effectful
for the effects, scotty for HTTP, net-mqtt for the link to the bot. It serves
the same API that `API.md` describes (`/public`, `/app`, `/backend`, and the
`dwp/api/*` and `dwp/bot/*` topics), so the apps, the web and the bot don't change
when it replaces the Python server.

It isn't deployed. The Python server stays the live one until this one has a
real store and has passed the same checks.

## Layout

| Module | What it holds |
| --- | --- |
| `API.Types` | Every body, reply and message on the wire, with the JSON the Python server uses |
| `API.Units` | What the plain numbers mean: `Timestamp` (epoch seconds), `Latitude`, `Longitude`, `Speed` |
| `API.Rules` | Pure rules: batch and event checks, names, ack lists, Hawaiʻi days |
| `API.Signed` | Ed25519 check of a signed `/app` POST, and the device id (person) from its key |
| `API.Handler` | The scotty app: every route, written against the effects only |
| `FX.Store` | The data: events, people, uploads, exports, health, push, sync, bot commands |
| `FX.Feed` | Live sessions: apply a rider's batch, take a snapshot, wait for change |
| `FX.Bus` | Messages to the bot (`dwp/api/*`) |
| `FX.Clock` | The time, so tests can fix it |
| `Store.Memory` | The store over an `IORef`, for tests and for trying things out |
| `Bus.Commands` | A `dwp/bot/*` command: apply it, send the new state, then the result |
| `Bus.MQTT` | The net-mqtt link: QoS 1, a persistent session, reconnects |
| `Config` | Settings from the environment (the same names as the hm module's) |
| `app/Main.hs` | Wires the interpreters and runs both listeners and the link |

`Api es = (Store :> es, Feed :> es, Bus :> es, Clock :> es, IOE :> es)` is all
the handler knows. Main runs it with `runStoreMemory`, `runFeedSTM`, `runBusQueue`
and `runClockIO`. The tests run the same app with a fixed clock and a bus that
keeps what was sent.

The handler owns the HTTP parts: auth, status codes, and wrapping a reply in
`{…, "state": …}`. The store owns the data rules: dedupe by `seq`, claims and
vouching, uploads only after a link. Pure rules live in `API.Rules`, so they're
tested without either one.

## Tests

`cabal test` runs hspec:

- **JSON shapes**: the bodies the apps send and the replies they read.
- **Rules**: the event checks and the batch limits.
- **Signed calls**: the Python server's own test vectors, so a device's id and
  signatures match.
- **Live feed**: sessions, quiet, finished, and each message said once.
- **HTTP handler**: each surface through `Network.Wai.Test`, with signed POSTs.
- **Bot commands**: apply, state then result, and refusals.

CI: `.github/workflows/haskell-api.yml`, on changes under `api/`.

## Not done yet

In the order I'd take them:

1. `Store.SQLite` (or DuckDB) over the Python server's tables, so it can run
   beside the Python server on a copy of its data and the replies can be compared.
2. A durable MQTT outbox in the store, and the resync on connect and on
   the bot's `hello` command (live/API.md; the Python server has it).
3. `/public/live/stream` (SSE from `Feed.waitFor`, with a timeout for pings).
4. `/backend/live/replay`, near filtering on `/app/live`, and the same guest
   names as `live/app_live.py`.
5. Dedupe of redelivered bot commands, and waking the push loop.
6. Push notifications (`live/app_push.py`, a loop beside the Python server).

Then: run it on aws1 on another port, compare it with the Python server, and
switch haproxy over.
