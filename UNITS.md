# Which unit does what

The services that make up downwind.pro, and which one owns each step of
each process. Hosts: **aws1** (EC2, public), **pitrick** (Pi 5 at home, holds
the dwp DuckDB), **standby** (EC2, takes pitrick's place when the house is
dark; its writers run only under `dwp-holder.target`, see `db/failover`).

## The units

| Unit | Host | Code | Owns |
|------|------|------|------|
| dwp-api | aws1 | `api/` (Haskell), `live/API.md` | Everything the apps and rider sites call: live runs, uploads, edits, exports, devices, push notifications. Its SQLite holds operational state; work for the backend goes out over MQTT (QoS 1, `mqtt_outbox`). |
| dwp-importer | pitrick (standby when it holds the DB) | `bot/dwp-importer`, `bot/importer.py`, `bot/import_queue.py`, `bot/app_work.py` | Turning GPX into runs (the import queue), and all of dwp-api's app work: uploads, exports, queued edits, trims, gear, glitches, splits. Asks publishd to publish. Says what happened as events on `dwp/events/<kind>`. Needs no Matrix. |
| dwp-matrix-bot | pitrick | `bot/matrix-bot` | The Matrix rooms: room GPX files and commands (`!foil`, `!trim`, `!sync`, ...), device link requests, admins' changes from the app, live run posts, conditions. Posts dwp-importer's events. Observer only for app work. |
| dwp-publishd | pitrick / standby | `db/publish` | Reading the DB and writing the site's data to S3 (runs, summaries, feeds). Coalesces requests. |
| dwp-db | pitrick / standby | `db/` (quack server) | The DuckDB (`~/db/dwp/dwp.duckdb`); writable only on the lease holder. |
| dwp-db-replicate | pitrick / standby | `db/replicate` | Copying the DB to aws1's replica. |
| dwp-buoys (timer) | pitrick / standby | `db/update-buoys` | Buoys, wind copy, forecasts, dwp-api table sync into DuckDB, dwp-api backup; then always publishes. |
| dwp-cam-motion / cam-ingest | pitrick / standby | `db/cams/` | Cam frames and motion. |
| dwp-live-wind, rating, surf-alerts, swell-forecast | aws1 | `live/` | Conditions feeds (watch feed, run rating, alerts). |
| GitHub Actions | GitHub | `.github/workflows/` | Building and deploying the web site from `main`. |

## Processes

**App upload (self-recorded or shared GPX).**
App outbox → dwp-api (`POST /app/uploads`, stores GPX, queues it, retries on a
schedule) → MQTT `dwp/api/upload` → dwp-importer (takes it, fetches the GPX,
merges other devices' copies, imports, keeps the original in S3) → publishd →
dwp-importer reports done/failed to dwp-api, which the app reads → event
`imported` → the bot posts it in rooms with "runs" on.

**Room GPX / zip / `!import`.** Bot → import queue → dwp-importer → publishd →
bot answers in the room.

**Drive sync (`!sync`, scheduled).** Bot → `db/drive-sync` (takes the rider's
import lock) → publish.

**Edits from apps and sites (from/to edits, trim, gear, glitch, split).**
App or site → dwp-api (keeps each until it's answered: edits until settled,
the others in `bot_requests` until `done`, resent at startup and on `hello`)
→ MQTT → dwp-importer (applies each once, publishes, answers `edit` or
`done`) → event `notice` only when a person should look.

**Exports (app).** dwp-api → MQTT `dwp/api/export` → dwp-importer builds the
zip and reports. `!export` in a room is the bot's own.

**Device linking.** App claim → dwp-api → MQTT `dwp/api/device` → the bot
posts it; a room admin's reply, or an admin in the app (`dwp/api/admin`),
links it through the bot (`dwp/bot/devices`).

**Live runs.** Apps → dwp-api (live map, push notifications) → MQTT
`dwp/api/live` → the bot posts start/end in rooms with "live" on.

**Publishing.** Anyone that changed the DB asks publishd (MQTT on the home
broker; aws1's on the standby); publishd writes S3, CloudFront serves it.

## Events (`dwp/events/<kind>`)

Published by dwp-importer for anyone to observe (QoS 1, from its outbox):

| Kind | Body | Observed by |
|------|------|-------------|
| `imported` | `{id, rider, run, url, source, text, html}` | the bot (rooms with "runs" on) |
| `notice` | `{id, text}` | the bot (the admin room) |

## Direction

Long term the apps compute the run's final form, the upload is something we
can just publish, and observers (Matrix, notifications, publishd) consume it.
Medium term the upload carries both the computed run and the raw GPX and the
importer notes where they differ (#176, #195).
