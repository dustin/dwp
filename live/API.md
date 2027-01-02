# dwp-api

The API behind api.downwind.pro, run by `live/dwp-api` on aws1. It serves
three audiences on three HTTP surfaces, each with one auth rule, and talks
to the backend (dwp-importer and the Matrix bot, see ../UNITS.md) only over MQTT.

| Surface    | Who                          | Auth                          | Reached from          |
|------------|------------------------------|-------------------------------|-----------------------|
| `/public`  | the live map, hub, anyone    | none, any origin (CORS `*`)   | internet              |
| `/app`     | apps, rider sites, CLI       | Ed25519 signature per request | internet              |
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
| `GET /public/live?riders=a,b&after=T` | `{now, seq, riders: [...], escorts: [...]}`: each rider's latest session that is live or finished within `FINISH_SHOWN`, its points after `T` (0: whole trail, thinned), gear, destination, ETA, latest message, `state` live/ended/quiet, `replay`, `alive` {t, hr} when the app has spoken since its last point (recording, GPS out), `pins` [{t, name, lat, lon}] (all of them in every read, each at the point nearest before its time; dwp #194) |
| `GET /public/live/stream?riders=a,b` | Server-Sent Events: the snapshot above, then each batch's new points as they land, and the state every `PING` s. Closes after `STREAM_FOR`; `EventSource` reconnects |
| `GET /public/runs` | `{day, spots: {kihei: {runs: [...]}, maliko: ...}}`: today's (HST) runs as everyone sees them, per start hour: `going: [{at, n}]`, `went`, `didntGo`, `rated: {n, avg}`, `who: {going: [rider], went: [rider]}` (linked riders by name, so the apps can pick out their crews, #95), and the same counts for devices nobody has linked as `unknown` (never named). Hidden devices are left out; a rider's devices count once. live-wind puts these in the watch files |
| `GET /public/health` | `{ok: true}` for the probe |

Rider and escort shapes are in `api/src/API/Live.hs` and `api/src/Live/Feed.hs`.

## `/app`: signed device calls

Every request is `POST` with a JSON body holding `key` (the device's Ed25519
public key, base64) and an `X-Signature` header: the signature of the exact
body bytes. A device is known by `device = sha256(key)[:32]`. Any device may
call; calls marked *linked* need the device linked to a rider (the bot's
link), and an unlinked device's request is refused with 400 `not linked`,
which apps hold and resend once linked.

Browsers on a rider's site (`https://<rider>.downwind.pro`) and command line
clients are devices too (dwp #97): they make an Ed25519 key, sign the same
way, and ask for a name with `claim` plus `kind: browser | cli` on
`/app/events`. The bot posts the claim like an app's (✅ links it), or the
rider's phone links it with the code it shows (`POST /app/link`). `/app`
answers CORS for `https://<one label>.downwind.pro` origins: the preflight,
and `Access-Control-Allow-Origin` on replies, with `X-Signature` allowed.

Every successful reply carries **`state`**, the device's whole view of
itself, so apps never ask separately:

```
state: {
  account: {name, status: pending|linked|refused|expired, why},
  mine:    [{run, kind, cmd, ...}],        // group's latest per run and kind, today + yesterday
  uploads: [{id, state, report, gearPending, retryAt, stuck, tries}],  // this rider's last 10
  export:  {id, state, url, expires, runs, size, why} | null,
  edits:   [{id, run, field, from, to, made, received, state, current, why, done, mine}]  // rider's, last 30 days, at most 50, newest first
  units:   {wind, speed, distance, temperature, height, clock, date}  // the person's display units (dwp #255)
}
```

| Route | Body | Reply (besides `state`) | Acked |
|-------|------|-------------------------|-------|
| `POST /app/events` | `{key, events: [{seq, ts, cmd, run, at?, score?}], claim?, devices?}`; `cmd` is `going`, `not-going` or `rate`. Empty `events` is the plain refresh. A `claim` may carry `via`, `model`, `os` and `ver` — how they heard about downwind.pro and what the app is — kept with the name; the server also keeps the address the call came from (`ip`) | `{acked: highest seq stored}` | disk |
| `POST /app/live` | `{key, session, spot, started, points: [{t, lat, lon, spd, hr}], messages?, foil?, board?, destination?, emoji?, escort?, near?, alive?: {t, hr}, pins?: [{t, name?}], downwind?, activity?, ended?, filler?}` (downwind/activity: what the run is, as the start screen picked it; activity is the activity slug, e.g. `sup_foil`, and crews filter notifications by both, dwp #116. pins: every pin of the run so far, sent again with each batch and kept in memory only, at most 200; one that can't be taken is left out, never refused; a filler's are ignored. emoji: the rider's map emoji, one emoji that isn't an escort icon or ⚠️ 📍 ✋, null clears; one that isn't taken is ignored, never refused, so the track still goes; acks/got: hint ids, anything else in them ignored; served as `emoji` on the rider in GET /public/live. alive: recording with no new fix; keeps the run live. filler: another device of the same rider recording the same run, e.g. the phone beside its watch, dwp #149; its points go into that session only where the session's own device has none within 30 s, it never starts, ends or changes the run, and an unknown session is refused "no such session"). A device's new session ends any other it left open, and a new escort ends its rider's other escorts; a banned rider, a session an admin ended, or one another device has gets 403, and the apps stop sharing that run. Only a batch that means nothing gets 400 (no session or start, no list of points or over 900, an escort filling a run), which the apps try again 2 min later; anything else that can't be taken is fitted or left out and the rest goes (dwp #227): a point out of range is left out (a heart rate or speed out of range just isn't said), unreadable gear, destination, route, alive, near or downwind says nothing, an escort's messages and a rider's hints are left out. A message's text is made one line and cut to 40 code points; a time outside the last 2 days to 2 min ahead becomes now; Need help with no words says Need help; one with no id or no words is left out and named in `left_out`. A message is `{id, t, text, urgent?}` plus whatever else the app puts with it (its look: `emoji`, `color`, `ack`), kept and passed on (≤ 1024 bytes, else left off) | `{last, messages?: [ids stored], left_out?: [{id, why}] (messages it can't take: don't send them again), near?: {now, riders, escorts}, crew?: [{name, session, role: rider\|escort, label, icon, for, last, points: [latest], hints}], sent?: [hints]}`. `crew`: what the rider's crew-mates (anyone sharing a crew) sent them in the last 10 min, wherever they are, in an escort hint's shape: an escort's hints for this rider (`to` names them, else its `for` does, else all), a rider's messages (no look: 💬 gray; Need help: 🆘 red, ack). Replays and test runs send nothing. `sent`: this session's own messages or hints of the last 10 min with `seen`/`got` receipts | memory |
| `POST /app/uploads` *linked* | `{key, id (UUID), name, foil, board, source?, gpx (base64)}` | `{upload}` | disk |
| `POST /app/uploads/gear` *linked* | `{key, id, foil, board}` | `{upload}` | disk |
| `POST /app/uploads/retry` *linked* | `{key, id, gpx? (base64)}` | `{upload}` | disk |
| `POST /app/push` | `{key, platform, app, token, started, ended, messages, help, going, unregistered_going, unregistered_started, unregistered_ended, unregistered_messages, unregistered_help, ask}`; the first five switches are "any registered user" and the last five "unregistered users". `help` and `unregistered_help` (Need help) are on unless they say `false`; an older app that sends no `unregistered_help` has `help` speak for both. A `riders`, a `replays` or a `guests` an older app sends is ignored — the device's rider's crew memberships say who it hears about now, a replay is not news, and each crew that covers everyone says the five kinds; `downwind_only` and `activities` (and the same under `unregistered_`) say which runs each of the two crews hears about (dwp #116): downwinds only, or any run, and of those only the listed activity slugs (null or empty: any); left out, they are kept as they are, and a new device hears downwinds only; `ask` = changes `[{rider, minutes: [..], every \| day}]` to the asks the device's group (its rider's devices, or its phone and that phone's watches) shares, `minutes: []` stops (see `api/src/API/Push.hs`) | the switches as stored, and `arriving`: what the group asks now | disk |
| `POST /app/crews` | `{key}` | `crews`: the crews the device's rider is in, then the two that cover everyone, each `{id, name, riders, virtual, going, started, ended, messages, help, downwind_only, activities}`. A device that isn't linked to a rider isn't refused — the two virtual crews are its own switches and have no roster, so there is nothing about a rider to withhold; it gets just those two | disk |
| `POST /app/crews/flags` *linked* | `{key, crew (UUID), going, started, ended, messages, help}`; the first four always, so a body that meant to turn one off doesn't turn the rest off with it. `help` may be left out (an older app): the crew's help is then kept as it is. `downwind_only` and `activities` (null or empty: any activity) may be added to say which runs this rider hears about in the crew (dwp #116; left out: kept as they are, downwinds only by default). Starts, finishes, destinations and messages go by them; a call for help, the message after one, plans and arrivals never do. Refused `not in that crew` for a crew the rider isn't in — an admin puts riders in crews (`/app/admin/change`), and a device may only say what it already agreed to | `crews`, as above | disk |
| `POST /app/units` | `{key, units: {wind?, speed?, distance?, temperature?, height?, clock?, date?}}` (dwp #255): wind `kn\|mph\|kmh\|ms`, speed `kmh\|mph\|kn`, distance `km\|mi\|nm`, temperature `c\|f`, height `ft\|m`, clock `24\|12`, date `iso\|mdy\|dmy`; one left out is the default. The rider's when linked, so every device of theirs reads it; otherwise the device group's, which the rider reads until they set their own. An unknown value is refused (400) | `{units}`: the whole setting as kept | disk |
| `POST /app/exports` *linked* | `{key, platform?, app?, token?}` | `{export}` | disk |
| `POST /app/trim` *linked* | `{key, run (the run's id), action: undo \| auto \| set}` (dwp #142); `set` also takes `start` and `end`, the kept part's first and last trackpoint times in epoch seconds, start before end (dwp #112) | `{trim: {run, action}}`; the bot does it, and the run's run.json shows it | outbox |
| `POST /app/link` *linked* | `{key, code}`: the 8 hex digits a browser or CLI shows (the start of its device hash; spaces, dashes and case don't matter). Links that device to this device's rider, as a phone vouches for its watch, only if it's a browser or CLI (`kind`) asking right now to be that rider, and the only one with that code (dwp #97) | `{linked: device}`; the bot hears the device changed | disk |
| `POST /app/glitch` *linked* | `{key, run (the run's id), action: drop \| restore}`; `drop` also takes `at`, the top-speed reading's time in epoch seconds (dwp #112) | `{glitch: {run, action}}`; the bot does it, and the run's run.json shows it | outbox |
| `POST /app/gear` *linked* | `{key, kind, name, to?, retired?, activities?}`: the rider's gear of that kind by that name (made if they have none), renamed to `to`, retired or not, and for those activities (`[]`: everything) (dwp #107) | `{gear: {kind, name}}`; the bot does it, and the rider's gear.csv shows it | outbox |
| `POST /app/split` *linked* | `{key, run (the run's id), action: split \| join}`; `split` also takes `at`, where to split in epoch seconds; `join` takes the first part (dwp #148) | `{split: {run, action}}`; the bot does it, and the rider's runs.csv shows it | outbox |
| `POST /app/edits` *linked* | `{key, edits: [{id (UUID, the device's), subject, run?, field, from?, to, made}]}`, 1 to 50 (dwp #175; see **Edits** below) | `{acked: [ids kept, now or before], refused: [{id, error}]}`: an acked edit may leave the outbox, a refused one isn't sent again | disk |
| `POST /app/run-checks` *linked* | `{key, checks: [{upload (UUID), rules (≥ 1), app, stats}]}`, 1 to 50 (dwp #195): the stats the phone worked out for an upload's run with run-rules.json version `rules`, keyed as testcases/runs/runs.json | `{acked: [uploads]}`: the ones the phone can forget, kept (stored under the upload's own id) or another rider's (never kept); an unlinked device, or an upload not here yet, gets nothing acked and sends again (dwp #200). One per upload, device, rules and build, so a resend changes nothing | disk |
| `POST /app/run-gear` *linked* | `{key, run (the run's id), kind (a gear kind), name}`; `name` as `!gear` takes it: a piece of a name, `new <name>`, or `unspecified` (dwp #97) | `{gear: {run, kind, name}}`; the bot does it, and the run's runs.csv shows it | outbox |
| `POST /app/admin` *admin* | `{key, days?}`: only a device linked to a rider in `admins` (otherwise 403 `admins only`) | `{push: {off, since}, requests: [devices with an open claim], devices: [heard from in the last `days`, default 7, as `/backend/devices`], bans: [{who, until}], admins: [{rider, added_by, added_at}], crews: [{id, name, riders}] (every real crew), motion: {everyone, riders: {rider: on}}, days}`. The state's `admin` says whether a device is one | none |
| `POST /app/admin/change` *admin* | `{key, op, ...}` (`api/src/API/Admin.hs`): `push {off}`; `hide`, `unhide`, `quiet`, `unquiet`, `refuse {target}` (the whole device hash); `ban {who, minutes}` (up to 30 days), `unban {who}`; `end {who, kind?}`; `link {target, rider, new?}`; `admin-add`, `admin-remove {rider}` (never yourself; the rider needs a linked device); `crew-new {name}` (1-40 characters, not another crew's name in any case), `crew-rename {crew, name}`, `crew-delete {crew}` (and its memberships), `crew-add`, `crew-remove {crew, rider}` — a rider added hears all four kinds in it, and one already in keeps their own flags; `motion {on, rider?}` (everyone's switch, or a rider's; a rider's `on: null` goes back to everyone's) | the `/app/admin` view after it. Each is logged (`admin_log`) and told to the bot (`admin`), which posts it in the admin room (a crew change with the crew's `crew` id and `crew_name`); a `link` is the bot's to do (it adds a `new` rider first) | none |
| `POST /app/motion/offer` *linked* | `{key, upload, bytes}` (dwp #265, `api/src/API/Motion.hs`): a watch motion capture (a gzipped CSV, #235) for the run with that upload id, `bytes` long (at most 256 MiB). Nothing of the file is sent yet | `{motion: {accept, why, retry, have, parts, part_bytes, complete}}`. `accept` false and `retry` false: drop it and carry on as before (the switch is off for the rider, the device isn't linked, the run is another rider's). `retry` true: keep it and offer again later (the run's upload isn't here yet). Accepted: send the parts not in `have`. Offering again with another size starts over; stale unfinished ones go after 14 days | disk |
| `POST /app/motion/part` *linked* | `{key, upload, part, data}`: part `part` (from 0) as base64, bytes `[part * part_bytes, (part + 1) * part_bytes)` of the file, the last one shorter (`part_bytes` is 4 MiB) | `{motion}` as above; `complete` once every part is in, when the phone can drop its copy. Switched off since the offer: `accept` false, and what was staged is dropped | disk |
| `POST /app/health-extras` *linked* | `{key, workouts: [{id, start, end, source, extras}]}` (see `api/src/API/Health.hs`; extras may carry activity, events [{t, type}] and hr_gaps [[from, to]] to explain recording gaps) | `{stored}` | disk |

### Edits

Every change to a run or to the rider's gear can go through `POST /app/edits`
(dwp #175), which replaces `/app/trim`, `/app/glitch`, `/app/split`,
`/app/run-gear` and `/app/gear` for new builds (those stay for old ones). The
device keeps each edit in an outbox and sends it until it's acked; the id it
made makes a resend harmless. Each edit says what the field was when the rider
asked (`from`) and what it's to be (`to`), and the bot settles it:

- `applied`: the field was `from` and is now `to`;
- `same`: it was already `to` (two devices asking for the same thing don't conflict);
- `conflict`: it was something else, which `current` says; nothing changed;
- `refused`: it can't be done (not the rider's run, no such activity), with `why`;
- `failed`: it should have worked and didn't, with `why`.

An object value (a pin, a trim, a gear item) is compared over the keys `to`
has, and a key already at its `to` doesn't count against `from`: a second save
that carries an earlier one's change again, from before that was published,
applies the rest instead of conflicting over it.

An object value is compared key by key, only the keys `to` has. Text values
are compared without regard to case. An edit with no `from` at all is from a
device that can't know the field (a run's wing, which runs.csv doesn't carry):
it applies whatever the field is, unless it's already `to`.

Each edit says what it's of, its `subject`: `run` (with the run's id as `run`),
`gear` (the rider's gear) or `rider`. dwp-api refuses a run's edit without a
run, and any other with one; the bot refuses a field that isn't the subject's,
and one it doesn't know (`unknown field: …`). An edit with no `subject` (a build
from before) is a run's if it has a run, the gear's for `gear-item`, else the
rider's. The fields:

| Field | Subject | Value |
|-------|---------|-------|
| `activity` | run | the activity's slug |
| `downwind` | run | `true` or `false` |
| `gear:<kind>` | run | the name of the rider's gear of that kind on the run (made if they have none by that name), or `null` for none |
| `trim` | run | `{start, end}`: the kept part's first and last times in epoch seconds, `null` for an end not trimmed; `to` may be `"auto"`, trimmed again where it starts or ends on land |
| `glitch:<tsi>` | run | `true` when the reading at that time (epoch seconds, as run.json's `dropped`) is left out of the top speed |
| `split` | run | `null`, or `{at, run}`: split at `at` (epoch seconds), the second part getting the id `run`, which the device makes |
| `join` | run | `{with}`: the run that starts where this one ends, joined back on; `null` once joined |
| `pin:<id>` | run | one of the run's pins (dwp #192; `id` as run.json's `pins` has it: a recorded pin's epoch milliseconds, or the UUID the device made for a pin it adds). `{t, lat, lon, note, description, icon, deleted, on_track}`, any of them in `to`, compared over `to`'s keys: `t` (epoch seconds) moves a recorded pin along the track, to the reading nearest it; `on_track` (an added pin's, `true` or `false`; recorded pins are always on it) puts an added pin on the track, where like a recorded pin it's at the reading nearest its `t` (any `lat`/`lon` sent are ignored), or takes it off; an added pin off the track takes `t`, `lat` and `lon` together and goes anywhere; `note` is its title, text as written (at most 200 characters) or `null`; `description` more text (trimmed, at most 1000) or `null`; `icon` one emoji (at most 8 code points, no ASCII or spaces) or `null` for 📍; `deleted` `true` hides it, `false` puts it back. `from` `null` with `{t, lat, lon, note?}` or `{t, on_track: true, note?}` adds a pin (`icon`, `description` allowed too) |
| `deleted` | run | `true` deletes the run, as the bot's `!delete` does (its record, trackpoints, trims, gear links, pins); `false` brings it back by importing again the files it was made from (dwp-api's kept upload GPX, or a room file from the originals archive), so it comes back with a new id, with the gear the upload has now and its recorded pins, but without trims, glitches, activity or pin edits made since. A run is deleted while it isn't in the database and a kept file of the rider's is recorded as having made it; with none, `false` is refused. The apps keep their recently deleted runs (30 days) to offer this |
| `gear-item:<kind>` | gear | `{name, retired, for}` of one of the rider's gear (`for`: activity slugs, `[]` for everything); `from` `null` makes it, and `from`'s `name` says which it is |
| `name` | rider | the rider's name as it's written (`riders.name`, at most 60 characters on one line), or `null` for none; shown on the hub, compare and replays, where the username is shown without one (dwp #213). Compared case and all |

A run the phone has but the server hasn't imported yet (dwp #176) is edited
by its upload's id as `run`: the bot holds the edit, unanswered and queued,
until that upload has made its run (`app_uploads`), then settles it on that
run. One whose upload is another rider's, made no run, or hasn't come in 30
days is refused.

The bot hears each new edit (`edit`), and its `edit` command settles it. A
device's state carries its rider's recent edits, so the apps show what's
waiting and how each went, and show a queued or applied edit on top of the
published files until they show it.

Run keys are `YYYY-MM-DD/<spot>/HH` (HST day, spot, start hour). The server
infers `went` itself from live sessions; `went` and `didnt-go` from a device
are refused.

## `/backend`: bulk reads on the tailnet

Bearer token (`services.dwp-api.tokenFile`), on the tailnet listener
(`--backend-listen`, aws1 :8485), which serves nothing else; haproxy never
passes `/backend`. Only for data too big or too bulky for MQTT messages.

| Route | Caller | Returns |
|-------|--------|---------|
| `GET /backend/sync?events=N&health=M&limit=L` | `db/run-events-sync` on pitrick | `{events, workouts, devices, crews, members, limit}`: up to `limit` events after id N and workouts' health extras after seq M, oldest first, plus every device something was said about, every crew and every crew membership (small, sent whole). Ask again from the last id and seq until both lists are short |
| `GET /backend/table/<name>?after=K&limit=L` | `db/run-events-sync` on pitrick | `{rows, limit}`: the rest of the log for the dwp database (dwp #179, `api/src/Store/Dump.hs`): `live_sessions`, `live_points`, `live_messages`, `live_hints`, `live_hint_receipts` (dwp #209), `records`, `push_sent`, `run_checks` and `admin_log` up to `limit` rows after key K (a JSON array in the table's key order), and `push_devices` (no token), `push_asks`, `exports` (no token), `device_calls` and `uploads` (no GPX) whole. Asking after a key says the database has every row before it: the live log and `push_sent` are deleted only then. Replays are left out |
| `POST /backend/records` | `live/rating`, `live/surf-alerts`, `live/swell-forecast` on aws1 (`live/api_record.py`) | `{acked, new}` for `{records: [{kind, stamp, body}]}`, kind `rating`, `alerts` or `swell`: each rating round, change of the surf alerts and swell forecast, for the dwp database (dwp #182, #184). A resend (same kind and stamp) is ignored; a record goes a month after it came, once synced |
| `GET /backend/snapshot` | `db/api-backup` on pitrick (update-buoys) | the whole log as one SQLite file (`VACUUM INTO`), for its backup (dwp #180) |
| `GET /backend/uploads/<id>/gpx` | bot import | the GPX file (kept after the import) |
| `GET /backend/uploads/kept` | bot start | `{uploads: [...]}`: imported uploads whose GPX is still kept, oldest first, as the MQTT `upload` message has them (`run` the one it became); copies settled `sameAs` another are left out (dwp #123) |
| `POST /backend/uploads/reimport?id=<uuid>` | bot start | `{upload}`: a done upload whose run the dwp database lost, queued again with `tries` one greater, so the bot imports it again (dwp #123). 400 unless it's done with its GPX kept |
| `GET /backend/devices?days=N` | bot `!people` | `{devices: [...]}`, devices with events, signed calls or changes in the last N days (0: all); each has `seen` and `agent` (its latest signed call and User-Agent) and `calls`: `[{path, agent, first, last, n}]` |
| `POST /backend/live/replay` | `dwp-live-replay` | `{last}`; replay batches into the live feed |
| `POST /backend/live/end` | bot `!end` | `{ended: [session]}`; body `{who, kind?}` (kind `escort` or `run`): the rider's (or guest's) open sessions end now, and later batches for them get 403 "this live session was ended" (until a restart). The apps keep recording |
| `POST /backend/live/ban` | bot `!ban`, `!unban` | `{until, ended}`; body `{who, minutes}`: no live sharing from that rider or guest until then (their open sessions end now; their batches get 403 "live sharing is off for N more min"); `minutes` 0 lifts it. Kept in `live_bans`, so a restart keeps it |
| `GET /backend/live/bans` | bot `!bans` | `{bans: [{who, until}]}`: bans not over yet |
| `GET /backend/admins` | bot `!admins` | `{admins: [{rider, added_by, added_at}]}` |
| `POST /backend/admins` | bot `!admin`, `!unadmin` | `{admins}`; body `{rider, admin: true\|false, by}` (by: the room admin). Adding needs the rider to have a linked device; a room admin may remove anyone. Logged in `admin_log` |
| `GET /backend/motion` | `db/motion-sync` on pitrick (update-buoys) | `{captures: [{upload, rider, device, bytes, parts, offered, complete}]}`: the complete watch motion captures, oldest first (dwp #265) |
| `GET /backend/motion/<upload>/file` | the dwp database, for `db/motion-sync` | the capture's gzipped CSV, its parts joined; 404 until it's complete |
| `POST /backend/motion/<upload>/done` | `db/motion-sync` | `{dropped}`: the database has it, so it's gone from here |
| `GET`, `POST /backend/motion-switch` | bot `!motion` | the switch, `{everyone, riders: {rider: on}}`; POST `{on, rider?, by?}` changes it as the admin op `motion` does, logged in `admin_log`. Off by default |
| `POST /backend/uploads/retry[?id=<uuid>]` | a person | `{uploads: [...]}`: failed uploads with no try coming, queued again for the bot — the one `id` names, or all of them. For asking after a fix of ours, once the schedule has run out or never applied (dwp #84). 400 when none is waiting |

## MQTT: the bot

"The bot" below is whichever worker handles that kind (../UNITS.md):
dwp-importer (bot/app_work.py) for upload, export, edit, trim, glitch,
gear, split and run-gear; the Matrix bot for device, live, push-held and
admin. Each has its own client id and subscribes to its kinds only; both
send `hello` and get `result`.

Topics on aws1's broker; the bot connects to it directly over the tailnet
(no bridge). All QoS 1. Each side publishes from a durable outbox,
dropping a message only on its PUBACK, and subscribes with a persistent
session (stable client id, clean session off), so nothing is lost while
either side is down. Every message is JSON with an `id`; the
receiver treats a repeated id as done.

### dwp-api → bot: `dwp/api/<kind>`

State messages: each carries the whole item as it now stands, so a repeat
or a late one settles the same way, and the bot never asks. At startup,
and on the bot's `hello`, dwp-api sends everything still open again (open claims,
uploads not done, with gear pending or stuck, exports not finished, edits not settled). Shapes are in
`api/src/API/Bus.hs`.

| Kind | Body | Bot does |
|------|------|----------|
| `device` | `{id, device: {device, claim, claimed, rider, refused, why, hidden, note, n, last, via, model, os, ver, ip, kind, ...}}` (`kind`: browser, cli, or null for an app) | posts a new claim in the main room, saying what the device is and where it came from; edits it once linked, refused or expired |
| `upload` | `{id, upload: {id, device, rider, name, foil, board, state, taken, report, seq, done, run, tries, stuck}}` | queued: takes it (`importing`), fetches the GPX, imports, reports `done`/`failed`. done with `seq > done`: puts the new gear on the run. queued with `tries` newer than the one just reported: it's a try again; an older `tries` is a resend to ignore |
| `export` | `{id, export: {id, rider, state, requested, taken}}` | queued: takes it (`building`), builds, reports |
| `trim` | `{id, trim: {rider, run, action, device, requested}}` | if the run is the rider's: `undo` keeps the whole run (as `!trim undo`), `auto` trims again where it starts or ends on land (as `!trim auto`), `set` (with `start`, `end`) keeps the run from `start` to `end` (as `!trim start/end`); then republishes. Kept and resent (startup, `hello`) until the importer sends `done` with its `request` id; the importer does each `request` once (dwp #214). While the dwp database is away the importer neither does nor answers it: it waits and is tried again every minute (dwp #226), as are queued edits |
| `glitch` | `{id, glitch: {rider, run, action, at?, device, requested}}` | if the run is the rider's: `drop` leaves the reading at `at` out of the top speed (as `!glitch`), `restore` puts every dropped reading back (as `!glitch undo`); then republishes. Resent until done, like `trim` |
| `gear` | `{id, gear: {rider, kind, name, to?, retired?, activities?, device, requested}}` | makes the rider's gear of that kind and name if there is none, then renames it (`to`), sets `retired` and what it's for (`activities`, as `!gearfor`) where given; then republishes. Resent until done, like `trim` |
| `split` | `{id, split: {rider, run, action, at?, device, requested}}` | if the run is the rider's: `split` cuts it in two at `at`, at least a minute inside its kept part (as `!split`), `join` puts back the run that starts within a minute of its end (as `!unsplit`); then republishes. Resent until done, like `trim` |
| `edit` | `{id, edit: {id, device, rider, run, field, from, to, made, received, state}}` | queued: reads the field, applies the edit if it's `from` (see **Edits**), republishes, and answers `edit` with how it went; anything but queued is the edit settled, and is ignored. Resent until settled |
| `run-gear` | `{id, gear: {rider, run, kind, name, device, requested}}` | if the run is the rider's and `kind` a gear kind: matches `name` as `!gear` does and puts it on the run (`unspecified` takes it off); then republishes. Resent until done, like `trim` |
| `live` | `{id, event: started|ended|quiet|message, session, rider, spot, started, last, ended, km, replay, message?}` | posts to rooms with live on |
| `admin` | `{id, by, device, op, at, ...the op's fields}`, plus `until`, `ended` for a ban, `ended` for an end | posts "<by> (app): …" in the admin room; for `link`, checks the rider (adding it first when `new`), then sends `devices` link, which settles the claim's post. Not resent: the outbox holds it until the broker has it |
| `result` | `{id, re, ok, why?, value?}` | answers the admin who sent command `re` |

### bot → dwp-api: `dwp/bot/<kind>`

Commands, each answered with `result` and, when it changed something, the
item's new state message.

| Kind | Body |
|------|------|
| `devices` | `{id, device (4+ chars of the hash), action: link|unlink|hide|unhide|quiet|unquiet|refuse|forget, rider?, note?}`; `quiet`: the device's group (its rider's devices, or its phone and that phone's watches) notifies only devices with `guests` on, as an unlinked device does |
| `upload` | `{id, upload, state: importing|done|failed, report?}` or `{id, upload, gear: seq, why?}`; a `failed` report may say `"final": true` when the file itself is at fault |
| `export` | `{id, export, state: building|done|failed, url?, expires?, runs?, size?, why?}` |
| `edit` | `{id, edit, state: applied|same|conflict|refused|failed, current?, why?}`; only a queued edit moves, and the same word again is answered as done |
| `done` | `{id, request}`: a `trim`, `run-gear`, `glitch`, `split` or `gear` request carried out (or refused); dwp-api stops sending it. The importer answers every one it hears, even one it couldn't do (it says why in the admin room), so none is sent forever |
| `hello` | `{id}`: sent by the bot on every connect; dwp-api sends everything still open again, as at its startup. The broker's session only holds what came after the bot's first subscribe, so this covers a bot that was never (or no longer) subscribed. |

A phone upload whose import failed is tried again by dwp-api every 60s while
its try is due (dwp #84): after each failure but the last, at +15m, +30m, +1h,
+2h, +4h, +8h, so a seventh failure ends it. Each try goes back to `queued`
with `tries` one greater and the GPX kept, so the bot imports it again. A
report the bot marks `"final": true` — a file with nothing to import in it, or
a foil that names none or several — gets no more tries. Once out, the upload
stands `failed` with `stuck: true`, the apps say so ("❌ Needs a look"), the bot
posts once in the main room, and it is sent again on the bot's `hello` so a bot
that was away still says so. A failed upload with no try coming is queued again
by a gear change (`POST /app/uploads/gear`): the rider may have fixed the very
foil or board the import refused. "Try again" in the apps is `POST
/app/uploads/retry`: the same upload queued at once (the device's GPX goes in
only if the server has none), never a copy. An import also settles every
failed upload of the rider's with the identical GPX (a copy an older app sent
again): done with the same run, `report.sameAs` naming the copy. At startup,
failures from before retries are settled by a copy of the same name that
imported, or else given one more try.

An imported upload keeps its GPX (dwp #123): the dwp database can
lose a run when it moves between pitrick and the standby, or when a copy older
than the import takes over. When the bot starts it asks for `GET
/backend/uploads/kept` and looks for each upload in the database's
`app_uploads`; one that isn't there is recorded if its run is, and otherwise
queued again with `POST /backend/uploads/reimport`. A run deleted, split or
replaced since its import keeps its `app_uploads` row, so it isn't brought
back.

The bot's only HTTP left is on demand, never polling: `GET
/backend/uploads/<id>/gpx` for an import, `GET /backend/devices` for
`!people`, and, once at start, `GET /backend/uploads/kept` with `POST
/backend/uploads/reimport` for runs the database lost.

## Inside dwp-api, no route

- Push alerts over APNs and FCM (`api/src/Push/`): run started/ended, messages,
  destinations, arrivals, going plans, finished exports. Never a replay: a run
  playing again is not news.
- Who hears them: the crews, folded. Each kind is the *any* of the crews that
  have the rider — they fold with a semigroup whose `<>` is "any", so a crew
  can add but never take away. A crew with nobody in it says nothing, and so
  does a rider in no crew.
- Three kinds of crew, and `POST /app/crews` lists all of them, each saying the
  same five kinds: going, start, end, messages and help (Need help, and the
  message after one). Help is on by default in every crew, real or virtual,
  and is folded like the rest: turning it off in one crew silences only that
  crew, and a rider still asks through any other crew covering them that has
  it on. A rider who had help off on every device when help became a crew's
  flag got it off in their crews too (`keepHelpOff` in
  `api/src/Store/Schema.hs`). A **real** one is a set of riders known by a uuid and shown
  by a name — the name is not the key, so it can be changed — made by an admin in
  the app and copied to the dwp database by `db/run-events-sync`; each rider's
  membership says which of going, start, end, messages and help *they* want to hear
  about in it. Two are **virtual**, made in `api/src/API/Crews.hs` with no row
  and no roster, to cover the riders no real crew has: **Any Registered User**
  is the device's own five switches (what it says for itself and for every
  rider known to it) and **Unregistered users** is the same five for a quiet
  rider's or a made-up name's news. Each rider is covered by exactly one of
  them, so which one speaks depends only on whether the rider is known. Both
  are set by `POST /app/push`, not by `POST /app/crews/flags`, and both are
  shown to a device that isn't linked to a rider — which is in no real crew
  and so has nothing else to say.
  `push_devices` keeps no list of riders it follows; an app's `riders` is
  ignored.
- `went` inferred from live sessions (`api/src/Live/Feed.hs`).
- Claim expiry on a timer.

## `/v1`

Gone (2026-12-12, with the Python server): every app build uses `/public`,
`/app` and `/backend`.
