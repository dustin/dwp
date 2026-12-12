# dwp-api

The API behind api.downwind.pro, run by `live/dwp-api` on aws1. It serves
three audiences on three HTTP surfaces, each with one auth rule, and talks
to the Matrix bot only over MQTT.

| Surface    | Who                          | Auth                          | Reached from          |
|------------|------------------------------|-------------------------------|-----------------------|
| `/public`  | the live map, hub, anyone    | none, any origin (CORS `*`)   | internet              |
| `/app`     | watch and phone apps         | Ed25519 signature per request | internet              |
| `/backend` | pitrick sync, bot, replays   | bearer token                  | tailnet listener only |
| MQTT       | the bot                      | the broker's                  | aws1 broker (tailnet) |

Rules that hold everywhere:

- **Common reads come from memory.** `/public` never touches SQLite.
- **Acks mean durable** unless a route says otherwise: a signed `/app` call is
  acked once its change is on disk (SQLite WAL, `synchronous=FULL`). Live points
  are the exception: acked in memory, written behind within a tick, drained on
  SIGTERM.
- **No polling.** Apps get their state back in every reply; the bot gets its work
  pushed over MQTT; viewers get a stream.
- **Resends are safe.** Every write is keyed by something the sender chose
  (event seq, upload UUID, message id, MQTT message id), so a repeat is a no-op.
- **Clients never block on the API** (apps and web): short timeouts, cached last
  state, outboxes. See the app rule in the project notes.

## `/public`: the live view

| Route | Returns |
|-------|---------|
| `GET /public/live?riders=a,b&after=T` | `{now, seq, riders: [...], escorts: [...]}`: each rider's latest session that is live or finished within `FINISH_SHOWN`, its points after `T` (0: whole trail, thinned), gear, destination, ETA, latest message, `state` live/ended/quiet, `replay` |
| `GET /public/live/stream?riders=a,b` | Server-Sent Events: the snapshot above, then each batch's new points as they land, and the state every `PING` s. Closes after `STREAM_FOR`; `EventSource` reconnects |
| `GET /public/health` | `{ok: true}` for the probe |

Rider and escort shapes are documented in `app_live.py`.

## `/app`: signed device calls

Every request is `POST` with a JSON body holding `key` (the device's Ed25519
public key, base64) and an `X-Signature` header: the signature of the exact
body bytes. A device is known by `person = sha256(key)[:32]`. Any device may
call; calls marked *linked* need the device linked to a rider (the bot's
link), and an unlinked device's request is refused with 400 `not linked`,
which apps hold and resend once linked.

Every successful reply carries **`state`**, the device's whole view of
itself, so apps never ask separately:

```
state: {
  account: {name, status: pending|linked|refused|expired, why},
  mine:    [{run, kind, cmd, ...}],        // group's latest per run and kind, today + yesterday
  uploads: [{id, state, report, gearPending}],  // this rider's last 10
  export:  {id, state, url, expires, runs, size, why} | null
}
```

| Route | Body | Reply (besides `state`) | Acked |
|-------|------|-------------------------|-------|
| `POST /app/events` | `{key, events: [{seq, ts, cmd, run, at?, score?}], claim?, devices?}`; `cmd` is `going`, `not-going` or `rate`. Empty `events` is the plain refresh | `{acked: highest seq stored}` | disk |
| `POST /app/live` | `{key, session, spot, started, points: [{t, lat, lon, spd, hr}], messages?, foil?, board?, destination?, escort?, near?, ended?}` | `{last, messages?: [ids stored], near?: {now, riders, escorts}}` | memory |
| `POST /app/uploads` *linked* | `{key, id (UUID), name, foil, board, source?, gpx (base64)}` | `{upload}` | disk |
| `POST /app/uploads/gear` *linked* | `{key, id, foil, board}` | `{upload}` | disk |
| `POST /app/push` | `{key, platform, app, token, riders, started, ended, messages, help, replays, guests, arriving, going}` (see `app_push.py`) | the switches as stored | disk |
| `POST /app/exports` *linked* | `{key, platform?, app?, token?}` | `{export}` | disk |
| `POST /app/health-extras` *linked* | `{key, workouts: [{id, start, end, source, extras}]}` (see `app_health.py`) | `{stored}` | disk |

Run keys are `YYYY-MM-DD/<spot>/HH` (HST day, spot, start hour). The server
infers `went` itself from live sessions; `went` and `didnt-go` from a device
are refused.

## `/backend`: bulk reads on the tailnet

Bearer token (`services.dwp-api.tokenFile`), on the tailnet listener
(`--backend-listen`, aws1 :8485), which serves nothing else; haproxy never
passes `/backend`. Only for data too big or too bulky for MQTT messages.

| Route | Caller | Returns |
|-------|--------|---------|
| `GET /backend/sync?events=N&health=M&limit=L` | `db/run-events-sync` on pitrick | `{events, workouts, people, limit}`: up to `limit` events after id N and workouts' health extras after seq M, oldest first, plus every device something was said about (small, sent whole). Ask again from the last id and seq until both lists are short |
| `GET /backend/uploads/<id>/gpx` | bot import | the GPX file |
| `GET /backend/people?days=N` | bot `!people` | `{people: [...]}`, devices with events or changes in the last N days |
| `POST /backend/live/replay` | `dwp-live-replay` | `{last}`; replay batches into the live feed |

## MQTT: the bot

Topics on aws1's broker; the bot connects to it directly over the tailnet
(no bridge). All QoS 1. Each side publishes from a durable outbox,
dropping a message only on its PUBACK, and subscribes with a persistent
session (stable client id, clean session off), so nothing is lost while
either side is down. Every message is JSON with an `id`; the
receiver treats a repeated id as done.

### dwp-api → bot: `dwp/api/<kind>`

State messages: each carries the whole item as it now stands, so a repeat
or a late one settles the same way, and the bot never asks. At startup,
and on the bot's `hello`, dwp-api sends everything still open again (open claims, uploads not done or
with gear pending, exports not finished). Shapes are in `api_bus.py`.

| Kind | Body | Bot does |
|------|------|----------|
| `person` | `{id, person: {person, claim, claimed, rider, refused, why, hidden, note, n, last, ...}}` | posts a new claim in the main room; edits it once linked, refused or expired |
| `upload` | `{id, upload: {id, person, rider, name, foil, board, state, taken, report, seq, done, run}}` | queued: takes it (`importing`), fetches the GPX, imports, reports `done`/`failed`. done with `seq > done`: puts the new gear on the run |
| `export` | `{id, export: {id, rider, state, requested, taken}}` | queued: takes it (`building`), builds, reports |
| `live` | `{id, event: started|ended|quiet|message, session, rider, spot, started, last, ended, km, replay, message?}` | posts to rooms with live on |
| `result` | `{id, re, ok, why?, value?}` | answers the admin who sent command `re` |

### bot → dwp-api: `dwp/bot/<kind>`

Commands, each answered with `result` and, when it changed something, the
item's new state message.

| Kind | Body |
|------|------|
| `people` | `{id, person (4+ chars of the hash), action: link|unlink|hide|unhide|refuse|forget (Haskell server only), rider?, note?}` |
| `upload` | `{id, upload, state: importing|done|failed, report?}` or `{id, upload, gear: seq, why?}` |
| `export` | `{id, export, state: building|done|failed, url?, expires?, runs?, size?, why?}` |
| `hello` | `{id}`: sent by the bot on every connect; dwp-api sends everything still open again, as at its startup. The broker's session only holds what came after the bot's first subscribe, so this covers a bot that was never (or no longer) subscribed. |

The bot's only HTTP left is on demand, never polling: `GET
/backend/uploads/<id>/gpx` for an import, and `GET /backend/people` for
`!people`.

## Inside dwp-api, no route

- Push alerts over APNs and FCM (`app_push.py`): run started/ended, messages,
  destinations, arrivals, going plans, finished exports.
- `went` inferred from live sessions (`feed.py`).
- Claim expiry on a timer.

## Migration from `/v1`

The old flat `/v1` app and public routes keep working until the app builds
and web that use the new paths are out; then they go. The bot's and the
sync's `/v1` routes are gone: the bot is on MQTT, the sync on `/backend`.

| `/v1` route | New |
|-------------|-----|
| `POST /v1/events` | `POST /app/events` |
| `POST /v1/live` | `POST /app/live` |
| `GET /v1/live`, `/v1/live/stream` | `/public/live`, `/public/live/stream` |
| `GET /v1/health` | `/public/health` |
| `POST /v1/uploads`, `/v1/uploads/gear` | `/app/uploads`, `/app/uploads/gear` |
| `POST /v1/uploads/status`, `/v1/exports/status` | gone: `state` in every reply |
| `POST /v1/push`, `/v1/exports`, `/v1/health/extras` | `/app/push`, `/app/exports`, `/app/health-extras` |
| `GET /v1/events`, `/v1/health/extras` (sync) | gone: `GET /backend/sync` |
| `GET /v1/uploads/<id>/gpx` | gone: `GET /backend/uploads/<id>/gpx` |
| `POST /v1/live/replay` | gone: `POST /backend/live/replay` |
| `GET /v1/uploads`, `/v1/exports`, `/v1/live/started`, `/v1/live/messages` (bot) | gone: MQTT `dwp/api/*` |
| `POST /v1/people`, `/v1/uploads/<id>`, `/v1/exports/<id>` (bot) | gone: MQTT `dwp/bot/*` |
| `GET /v1/people` | gone: sync `GET /backend/sync`; `!people` `GET /backend/people` |
| `GET /v1/uploads?state=trial`, trial uploads | gone |
| tokenless reads listener (`--reads-listen`) | gone: pitrick sends the token |
