-- One-off migration for dwp #179 (everything into the database): the rest
-- of dwp-api's log (live runs, uploads in every state, device calls,
-- exports, notifications) and the conditions services' records (ratings,
-- surf alerts, swell forecasts).
--
-- Run it once against the database before the deploy that brings the sync
-- (DWP_DB is the directory holding quack-init.sql, e.g. ~/.config/duckq/dwp):
--
--   cd "$DWP_DB" && duckdb --init quack-init.sql < .../db/migrate-sync-all.sql
--
-- Keep it in step with db/schema.sql. Re-running it is harmless.

use dwp;

-- The rest of dwp-api's log on aws1 (dwp #179), copied by run-events-sync
-- from GET /backend/table/<name> (api/src/Store/Dump.hs). Columns mirror
-- dwp-api's own; times in DOUBLE columns are epoch seconds (the server's
-- clock unless the column says the device's), kept exact so the sync can
-- page by them. Left out on purpose: push tokens, replays of runs already
-- stored, queues, and the GPX itself (kept in the originals archive).

-- Live runs as the apps sent them (dwp #181): every session, escorts
-- included, with its points and quick messages.
CREATE TABLE IF NOT EXISTS live_sessions(
  id VARCHAR PRIMARY KEY,  -- the app's UUID for the run
  device VARCHAR,
  rider VARCHAR,
  spot VARCHAR,
  started DOUBLE,          -- the device's clock
  last DOUBLE,             -- the latest point's t
  ended DOUBLE,            -- when the last batch said so
  went BIGINT,             -- the went event it added (run_events.id), 0 if the group already had one
  foil VARCHAR,
  board VARCHAR,
  dest VARCHAR,            -- the rider's destination (private, dwp #136: never published)
  dest_lat DOUBLE,
  dest_lon DOUBLE,
  dest_seq BIGINT,
  dest_at DOUBLE,
  escort VARCHAR,          -- an escort's icon; null for a rider's run
  escort_label VARCHAR,
  escort_for VARCHAR,      -- JSON: the riders it escorts
  downwind BIGINT,
  changed DOUBLE           -- dwp-api's last write of it; the sync pages by it
);
CREATE TABLE IF NOT EXISTS live_points(
  session VARCHAR,
  t DOUBLE,                -- the device's clock
  lat DOUBLE,
  lon DOUBLE,
  spd DOUBLE,              -- m/s
  hr INTEGER,
  got DOUBLE,              -- when dwp-api stored it; the sync pages by it
  PRIMARY KEY (session, t)
);
CREATE TABLE IF NOT EXISTS live_messages(
  session VARCHAR,
  id VARCHAR,
  t DOUBLE,                -- when it was sent, the device's clock
  text VARCHAR,
  urgent BOOLEAN,          -- alerts everyone, stays on the map
  received DOUBLE,
  PRIMARY KEY (session, id)
);

-- App uploads in every state (dwp #183), as dwp-api has them; app_uploads
-- records which imported, as what.
CREATE TABLE IF NOT EXISTS app_upload_log(
  id VARCHAR PRIMARY KEY,  -- the app's UUID
  device VARCHAR,
  rider VARCHAR,
  received TIMESTAMP WITH TIME ZONE,
  name VARCHAR,
  foil VARCHAR,
  board VARCHAR,
  state VARCHAR,           -- queued, importing, done, failed
  taken TIMESTAMP WITH TIME ZONE,
  finished TIMESTAMP WITH TIME ZONE,
  report VARCHAR,          -- JSON: {text, url, run} or {why, final?}
  tries INTEGER,
  retry_at TIMESTAMP WITH TIME ZONE,
  stuck BOOLEAN,           -- out of tries, for a person to look at
  source VARCHAR,
  gear_seq INTEGER,
  gear_done INTEGER,
  gear_error VARCHAR,
  app VARCHAR,             -- what recorded it: the GPX's creator
  gpx_kept BOOLEAN         -- dwp-api still holds the GPX
);

-- Each device's signed calls by path and User-Agent (dwp #185): app builds over time.
CREATE TABLE IF NOT EXISTS device_calls(
  device VARCHAR,
  path VARCHAR,
  agent VARCHAR,
  first TIMESTAMP WITH TIME ZONE,
  last TIMESTAMP WITH TIME ZONE,
  n BIGINT,
  PRIMARY KEY (device, path, agent)
);

-- Data exports the apps asked for (dwp #185), without the push token.
CREATE TABLE IF NOT EXISTS app_exports(
  id VARCHAR PRIMARY KEY,
  device VARCHAR,
  rider VARCHAR,
  requested DOUBLE,
  state VARCHAR,           -- queued, building, done, failed
  taken DOUBLE,
  finished DOUBLE,
  platform VARCHAR,
  app VARCHAR,
  url VARCHAR,
  expires DOUBLE,
  runs INTEGER,
  size BIGINT,
  why VARCHAR,
  notified BOOLEAN
);

-- Live run notifications (dwp #185): who signed up for what (no token),
-- the "tell me when close" asks, and what was sent. Rows dwp-api drops
-- stay here.
CREATE TABLE IF NOT EXISTS push_devices(
  device VARCHAR PRIMARY KEY,
  platform VARCHAR,        -- apns, apns-sandbox, fcm
  app VARCHAR,
  started BOOLEAN,
  ended BOOLEAN,
  updated DOUBLE,
  messages BOOLEAN,
  help BOOLEAN,
  arriving INTEGER,        -- minutes from the destination (0: off)
  going BOOLEAN,
  unregistered_going BOOLEAN,
  unregistered_started BOOLEAN,
  unregistered_ended BOOLEAN,
  unregistered_messages BOOLEAN
);
CREATE TABLE IF NOT EXISTS push_asks(
  device VARCHAR,
  rider VARCHAR,
  minutes INTEGER,
  day VARCHAR,             -- HST date a today-only ask is for; null: every run
  fired VARCHAR,           -- HST date a today-only ask was used
  PRIMARY KEY (device, rider, minutes)
);
CREATE TABLE IF NOT EXISTS push_sent(
  session VARCHAR,         -- a live session, or plan:<run>:<rider or device>
  kind VARCHAR,            -- started, ended, message:<id>, plan:<event id>, ...
  sent_at DOUBLE,          -- dwp-api's at (a reserved word here)
  sent INTEGER,            -- devices it went to (0: skipped)
  PRIMARY KEY (session, kind)
);

-- What the conditions services on aws1 made (dwp #182, #184), through
-- dwp-api's records: every run rating round (with the features, caps and
-- model scores behind it), each change of the Maui surf alerts, and every
-- swell forecast off Pauwela. body is the JSON as sent.
CREATE TABLE IF NOT EXISTS conditions_records(
  id BIGINT PRIMARY KEY,   -- dwp-api's
  kind VARCHAR,            -- rating, alerts, swell
  stamp VARCHAR,           -- the service's own stamp
  received DOUBLE,         -- when dwp-api stored it; the sync pages by it
  body JSON
);
CREATE OR REPLACE VIEW conditions_rating AS
SELECT stamp::TIMESTAMPTZ AS ts, body->>'$.rating.rec' AS rec,
       (body->>'$.rating.kihei')::DOUBLE AS kihei, (body->>'$.rating.ns')::DOUBLE AS ns,
       body->>'$.model' AS model, body->'$.features' AS features, body->'$.caps' AS caps,
       body->'$.mins' AS mins, body->'$.scores' AS scores, body->'$.rating.surf' AS surf
FROM conditions_records WHERE kind = 'rating';
CREATE OR REPLACE VIEW surf_alerts AS
SELECT r.stamp::TIMESTAMPTZ AS ts, a.value->>'event' AS event, a.value->>'headline' AS headline,
       a.value->>'ends' AS ends, a.value->'shores' AS shores, a.value AS alert
FROM conditions_records r, json_each(r.body->'$.alerts') a WHERE r.kind = 'alerts';
CREATE OR REPLACE VIEW swell_forecast AS
SELECT r.stamp::TIMESTAMPTZ AS issued, (h.value->>'t')::TIMESTAMPTZ AS ts,
       (h.value->>'hs')::DOUBLE AS hs_ft, (h.value->>'tp')::DOUBLE AS tp_s, (h.value->>'dp')::DOUBLE AS dp,
       (h.value->>'sh')::DOUBLE AS swell_ft, (h.value->>'sp')::DOUBLE AS swell_s, (h.value->>'sd')::DOUBLE AS swell_dir,
       (h.value->>'wh')::DOUBLE AS wind_sea_ft
FROM conditions_records r, json_each(r.body->'$.hours') h WHERE r.kind = 'swell';
