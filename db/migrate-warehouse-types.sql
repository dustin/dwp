-- One-off (thread "Clean up warehouse schema types", 2026-12-29): proper
-- types for the columns that held something else. Epoch seconds (DOUBLE)
-- become TIMESTAMPTZ; JSON text becomes JSON; lists of riders and
-- activities become VARCHAR[]; dates and times held as text become DATE
-- and TIME; live_sessions.downwind becomes BOOLEAN and went becomes
-- went_event, null where it was 0. schema.sql has the new tables.
--
-- Each table is rebuilt (renamed aside, made anew, its rows copied over
-- converted, the old one dropped), since DuckDB won't change a column's
-- type in place where a key or a view depends on it. One transaction:
-- if any value won't convert, nothing changes.
--
-- Run it once with duckq on pitrick, right after switching pitrick to the
-- code that writes the new types (run-events-sync, route). In between,
-- the sync fails and publish refuses (schema_check); both pick up after.
--
--     duckq < db/migrate-warehouse-types.sql
USE dwp;
BEGIN;

DROP VIEW IF EXISTS app_admins;
DROP VIEW IF EXISTS conditions_rating;
DROP VIEW IF EXISTS surf_alerts;
DROP VIEW IF EXISTS swell_forecast;
DROP VIEW IF EXISTS run_check_diffs;
DROP VIEW IF EXISTS run_health_match;
DROP VIEW IF EXISTS run_event_state;

ALTER TABLE routes RENAME TO routes_old;
CREATE TABLE routes(
  route VARCHAR, -- a slug, e.g. 'pailolo'
  "name" VARCHAR, -- what riders see, e.g. 'Pailolo Channel'
  start_lat DOUBLE, start_lon DOUBLE, start_r DOUBLE, -- the start area (meters)
  finish_lat DOUBLE, finish_lon DOUBLE, finish_r DOUBLE, -- the finish (meters)
  finish_name VARCHAR, -- e.g. 'Kaunakakai'; null: the name
  activities VARCHAR[], -- the track set's activities that count; null: all
  warn_m DOUBLE, -- warn this near an edge; null: 100
  pickup_m DOUBLE, -- a run this near the start area picks it up; null: 2000
  updated_at TIMESTAMPTZ
);
INSERT INTO routes BY NAME SELECT * REPLACE (CASE WHEN len(list_filter(list_transform(string_split(activities, ','), lambda x: trim(x)), lambda x: x <> '')) > 0 THEN list_filter(list_transform(string_split(activities, ','), lambda x: trim(x)), lambda x: x <> '') END AS "activities") FROM routes_old;
DROP TABLE routes_old;

ALTER TABLE route_edges RENAME TO route_edges_old;
CREATE TABLE route_edges(
  route VARCHAR,
  side VARCHAR, -- 'left', 'right' or 'center'
  source VARCHAR, -- 'suggested' or 'drawn'
  coords JSON,
  made_at TIMESTAMPTZ
);
INSERT INTO route_edges BY NAME SELECT * REPLACE (coords::JSON AS "coords") FROM route_edges_old;
DROP TABLE route_edges_old;

ALTER TABLE run_events RENAME TO run_events_old;
CREATE TABLE run_events(
  id BIGINT PRIMARY KEY,
  device VARCHAR,
  seq BIGINT,      -- the device's own counter; the highest wins
  ts TIMESTAMP WITH TIME ZONE,        -- when the device made it
  received TIMESTAMP WITH TIME ZONE,  -- when the server stored it
  cmd VARCHAR,     -- going, not-going, went, didnt-go, rate; clear-outcome, clear-rate (undo)
  run VARCHAR,
  day DATE,
  spot VARCHAR,
  hour INTEGER,
  start_at TIME,  -- going: when the rider means to start ("at" is reserved)
  score INTEGER    -- rate: 0-10
);
INSERT INTO run_events BY NAME SELECT * REPLACE (nullif(start_at, '')::TIME AS "start_at") FROM run_events_old;
DROP TABLE run_events_old;

ALTER TABLE app_edits RENAME TO app_edits_old;
CREATE TABLE app_edits(
  id UUID PRIMARY KEY,         -- made by the device when the rider asked
  device VARCHAR,              -- the device that sent it
  rider VARCHAR,
  run VARCHAR,                 -- the run's id (dwid); empty unless subject is run
  field VARCHAR,               -- activity, downwind, gear:<kind>, trim, glitch:<tsi>, split, join (a run's); gear-item:<kind> (gear); name (rider)
  from_value JSON,             -- what it was when asked; null when the device couldn't know
  to_value JSON,               -- what it's to be
  made TIMESTAMP WITH TIME ZONE,      -- when the rider asked (the device's clock)
  received TIMESTAMP WITH TIME ZONE,  -- when dwp-api took it
  state VARCHAR,               -- queued, applied, same, conflict, refused, failed
  current_value JSON,          -- for a conflict, what the field was instead
  why VARCHAR,                 -- for refused or failed
  done TIMESTAMP WITH TIME ZONE,      -- when the bot settled it
  changed TIMESTAMP WITH TIME ZONE,   -- the latest of received and done; the sync reads from its max
  subject VARCHAR              -- what it's of: run, gear or rider
);
INSERT INTO app_edits BY NAME SELECT * REPLACE (nullif(from_value, '')::JSON AS "from_value", nullif(to_value, '')::JSON AS "to_value", nullif(current_value, '')::JSON AS "current_value") FROM app_edits_old;
DROP TABLE app_edits_old;

ALTER TABLE run_health RENAME TO run_health_old;
CREATE TABLE run_health(
  rider VARCHAR,
  workout VARCHAR,          -- the workout's id on the phone
  start_ts TIMESTAMP WITH TIME ZONE,
  end_ts TIMESTAMP WITH TIME ZONE,
  source VARCHAR,           -- what recorded it: "Workout", "Downwind Pro", ...
  resting_hr DOUBLE,        -- that day's resting heart rate
  hr_recovery DOUBLE,       -- bpm dropped in the minute after
  active_kcal DOUBLE,
  water_temp_c DOUBLE,
  effort DOUBLE,            -- effort score, 1-10
  zones JSON,               -- [{lower, upper, seconds}]: the heart rate zones it was recorded with
  activity VARCHAR,         -- paddle, surf, water, sail (null: one of those, sent before 2026-12-14), or any other kind during a run
  diag JSON,                -- {events: [{t, type}], hr_gaps: [[from, to]]}: pauses etc. and over a minute without heart rate (epoch seconds)
  received TIMESTAMP WITH TIME ZONE,
  seq BIGINT,               -- dwp-api's change counter; the sync reads after max(seq)
  PRIMARY KEY (rider, workout)
);
INSERT INTO run_health BY NAME SELECT * REPLACE (nullif(zones, '')::JSON AS "zones", nullif(diag, '')::JSON AS "diag") FROM run_health_old;
DROP TABLE run_health_old;

ALTER TABLE live_sessions RENAME TO live_sessions_old;
CREATE TABLE live_sessions(
  id VARCHAR PRIMARY KEY,  -- the app's UUID for the run
  device VARCHAR,
  rider VARCHAR,
  spot VARCHAR,
  started TIMESTAMPTZ,     -- the device's clock
  last TIMESTAMPTZ,        -- the latest point's t
  ended TIMESTAMPTZ,       -- when the last batch said so
  went_event BIGINT,       -- the went run event it added when it ended (run_events.id); null while
                           -- it hasn't ended, or if the rider's group had already said they went
  foil VARCHAR,
  board VARCHAR,
  dest VARCHAR,            -- the rider's destination (private, dwp #136: never published)
  dest_lat DOUBLE,
  dest_lon DOUBLE,
  dest_seq BIGINT,
  dest_at TIMESTAMPTZ,
  escort VARCHAR,          -- an escort's icon; null for a rider's run
  escort_label VARCHAR,
  escort_for VARCHAR[],    -- the riders it escorts
  downwind BOOLEAN,        -- what the app said the run is; null: it didn't say (taken as a downwind)
  changed TIMESTAMPTZ,     -- dwp-api's last write of it; the sync pages by it
  emoji VARCHAR,           -- the rider's map emoji, as the app sent it
  stopped TIMESTAMPTZ      -- when an admin ended it (bot !end, !ban): more from it was refused (dwp #199)
);
INSERT INTO live_sessions BY NAME SELECT * EXCLUDE (went) REPLACE (to_timestamp("started") AS "started", to_timestamp("last") AS "last", to_timestamp("ended") AS "ended", to_timestamp("dest_at") AS "dest_at", to_timestamp("changed") AS "changed", to_timestamp("stopped") AS "stopped", nullif(escort_for, '')::JSON::VARCHAR[] AS "escort_for", downwind::BOOLEAN AS "downwind"), nullif(went, 0) AS went_event FROM live_sessions_old;
DROP TABLE live_sessions_old;

ALTER TABLE live_points RENAME TO live_points_old;
CREATE TABLE live_points(
  session VARCHAR,
  t TIMESTAMPTZ,           -- the device's clock
  lat DOUBLE,
  lon DOUBLE,
  spd DOUBLE,              -- m/s
  hr INTEGER,
  got TIMESTAMPTZ,         -- when dwp-api stored it; the sync pages by it
  PRIMARY KEY (session, t)
);
INSERT INTO live_points BY NAME SELECT * REPLACE (to_timestamp("t") AS "t", to_timestamp("got") AS "got") FROM live_points_old;
DROP TABLE live_points_old;

ALTER TABLE live_messages RENAME TO live_messages_old;
CREATE TABLE live_messages(
  session VARCHAR,
  id VARCHAR,
  t TIMESTAMPTZ,           -- when it was sent, the device's clock
  text VARCHAR,
  urgent BOOLEAN,          -- alerts everyone, stays on the map
  received TIMESTAMPTZ,
  stored TIMESTAMPTZ,      -- when dwp-api wrote it (server clock): what the sync pages by
  extra JSON,              -- its look (emoji, color, ack): unified messages; kept if already added
  PRIMARY KEY (session, id)
);
INSERT INTO live_messages BY NAME SELECT * REPLACE (to_timestamp("t") AS "t", to_timestamp("received") AS "received", to_timestamp("stored") AS "stored") FROM live_messages_old;
DROP TABLE live_messages_old;

ALTER TABLE live_hints RENAME TO live_hints_old;
CREATE TABLE live_hints(
  session VARCHAR,
  id VARCHAR,
  t TIMESTAMPTZ,           -- when it was sent, the device's clock
  kind VARCHAR,            -- wider, in, hazard, here, boat, wait, message
  text VARCHAR,            -- the escort's own words, if any
  to_riders VARCHAR[],     -- the riders it's for; empty: everyone the escort is with
  lat DOUBLE,
  lon DOUBLE,
  extra JSON,              -- its other keys (emoji, color, aim, ack...)
  received TIMESTAMPTZ,    -- server clock
  stored TIMESTAMPTZ,      -- when dwp-api wrote it (server clock): what the sync pages by
  PRIMARY KEY (session, id)
);
INSERT INTO live_hints BY NAME SELECT * REPLACE (to_timestamp("t") AS "t", to_timestamp("received") AS "received", to_timestamp("stored") AS "stored", to_riders::VARCHAR[] AS "to_riders") FROM live_hints_old;
DROP TABLE live_hints_old;

ALTER TABLE live_hint_receipts RENAME TO live_hint_receipts_old;
CREATE TABLE live_hint_receipts(
  session VARCHAR,
  hint VARCHAR,
  state VARCHAR,           -- got or acked
  said_at TIMESTAMPTZ,     -- server clock: when the device said so
  stored TIMESTAMPTZ,      -- when dwp-api wrote it (server clock): what the sync pages by
  PRIMARY KEY (session, hint, state)
);
INSERT INTO live_hint_receipts BY NAME SELECT * REPLACE (to_timestamp("said_at") AS "said_at", to_timestamp("stored") AS "stored") FROM live_hint_receipts_old;
DROP TABLE live_hint_receipts_old;

ALTER TABLE app_upload_log RENAME TO app_upload_log_old;
CREATE TABLE app_upload_log(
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
  report JSON,             -- {text, url, run} or {why, final?}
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
INSERT INTO app_upload_log BY NAME SELECT * REPLACE (nullif(report, '')::JSON AS "report") FROM app_upload_log_old;
DROP TABLE app_upload_log_old;

ALTER TABLE app_exports RENAME TO app_exports_old;
CREATE TABLE app_exports(
  id VARCHAR PRIMARY KEY,
  device VARCHAR,
  rider VARCHAR,
  requested TIMESTAMPTZ,
  state VARCHAR,           -- queued, building, done, failed
  taken TIMESTAMPTZ,
  finished TIMESTAMPTZ,
  platform VARCHAR,
  app VARCHAR,
  url VARCHAR,
  expires TIMESTAMPTZ,
  runs INTEGER,
  size BIGINT,
  why VARCHAR,
  notified BOOLEAN
);
INSERT INTO app_exports BY NAME SELECT * REPLACE (to_timestamp("requested") AS "requested", to_timestamp("taken") AS "taken", to_timestamp("finished") AS "finished", to_timestamp("expires") AS "expires") FROM app_exports_old;
DROP TABLE app_exports_old;

ALTER TABLE push_devices RENAME TO push_devices_old;
CREATE TABLE push_devices(
  device VARCHAR PRIMARY KEY,
  platform VARCHAR,        -- apns, apns-sandbox, fcm
  app VARCHAR,
  started BOOLEAN,
  ended BOOLEAN,
  updated TIMESTAMPTZ,
  messages BOOLEAN,
  help BOOLEAN,
  arriving INTEGER,        -- minutes from the destination (0: off)
  going BOOLEAN,
  unregistered_going BOOLEAN,
  unregistered_started BOOLEAN,
  unregistered_ended BOOLEAN,
  unregistered_messages BOOLEAN,
  unregistered_help BOOLEAN -- Need help from unregistered riders; null: as help (set by an older app)
);
INSERT INTO push_devices BY NAME SELECT * REPLACE (to_timestamp("updated") AS "updated") FROM push_devices_old;
DROP TABLE push_devices_old;

ALTER TABLE push_asks RENAME TO push_asks_old;
CREATE TABLE push_asks(
  device VARCHAR,
  rider VARCHAR,
  minutes INTEGER,
  day DATE,                -- HST date a today-only ask is for; null: every run
  fired DATE,              -- HST date a today-only ask was used
  PRIMARY KEY (device, rider, minutes)
);
INSERT INTO push_asks BY NAME SELECT * REPLACE (nullif(day, '')::DATE AS "day", nullif(fired, '')::DATE AS "fired") FROM push_asks_old;
DROP TABLE push_asks_old;

ALTER TABLE push_sent RENAME TO push_sent_old;
CREATE TABLE push_sent(
  session VARCHAR,         -- a live session, or plan:<run>:<rider or device>
  kind VARCHAR,            -- started, ended, message:<id>, plan:<event id>, ...
  sent_at TIMESTAMPTZ,     -- dwp-api's at (a reserved word here)
  sent INTEGER,            -- devices it went to (0: skipped)
  PRIMARY KEY (session, kind)
);
INSERT INTO push_sent BY NAME SELECT * REPLACE (to_timestamp("sent_at") AS "sent_at") FROM push_sent_old;
DROP TABLE push_sent_old;

ALTER TABLE app_run_checks RENAME TO app_run_checks_old;
CREATE TABLE app_run_checks(
  id BIGINT PRIMARY KEY,   -- dwp-api's; the sync pages by it
  upload VARCHAR,          -- app_uploads.upload
  rider VARCHAR,
  device VARCHAR,
  rules INTEGER,           -- run-rules.json's version
  app VARCHAR,             -- the build
  stats JSON,
  received TIMESTAMPTZ     -- when dwp-api stored it
);
INSERT INTO app_run_checks BY NAME SELECT * REPLACE (to_timestamp("received") AS "received") FROM app_run_checks_old;
DROP TABLE app_run_checks_old;

ALTER TABLE app_admin_log RENAME TO app_admin_log_old;
CREATE TABLE app_admin_log(
  id BIGINT PRIMARY KEY,   -- dwp-api's; the sync pages by it
  logged TIMESTAMPTZ,      -- dwp-api's clock (its "at")
  admin VARCHAR,
  device VARCHAR,
  op VARCHAR,              -- push, hide, unhide, quiet, unquiet, refuse, ban, unban, end, link, admin-add, admin-remove
  args JSON,
  refused VARCHAR
);
INSERT INTO app_admin_log BY NAME SELECT * REPLACE (to_timestamp("logged") AS "logged") FROM app_admin_log_old;
DROP TABLE app_admin_log_old;

ALTER TABLE conditions_records RENAME TO conditions_records_old;
CREATE TABLE conditions_records(
  id BIGINT PRIMARY KEY,   -- dwp-api's
  kind VARCHAR,            -- rating, alerts, swell
  stamp TIMESTAMPTZ,       -- the service's own stamp
  received TIMESTAMPTZ,    -- when dwp-api stored it; the sync pages by it
  body JSON
);
INSERT INTO conditions_records BY NAME SELECT * REPLACE (to_timestamp("received") AS "received", stamp::TIMESTAMPTZ AS "stamp") FROM conditions_records_old;
DROP TABLE conditions_records_old;

CREATE VIEW app_admins AS
SELECT rider, admin AS added_by, logged AS added_at
FROM (
  SELECT args->>'rider' AS rider, op, admin, logged,
         row_number() OVER (PARTITION BY args->>'rider' ORDER BY id DESC) AS n
  FROM app_admin_log
  WHERE op IN ('admin-add', 'admin-remove') AND refused IS NULL
)
WHERE n = 1 AND op = 'admin-add';

CREATE VIEW conditions_rating AS
SELECT stamp AS ts, body->>'$.rating.rec' AS rec,
       (body->>'$.rating.kihei')::DOUBLE AS kihei, (body->>'$.rating.ns')::DOUBLE AS ns,
       body->>'$.model' AS model, body->'$.features' AS features, body->'$.caps' AS caps,
       body->'$.mins' AS mins, body->'$.scores' AS scores, body->'$.rating.surf' AS surf
FROM conditions_records WHERE kind = 'rating';

CREATE VIEW surf_alerts AS
SELECT r.stamp AS ts, a.value->>'event' AS event, a.value->>'headline' AS headline,
       a.value->>'ends' AS ends, a.value->'shores' AS shores, a.value AS alert
FROM conditions_records r, json_each(r.body->'$.alerts') a WHERE r.kind = 'alerts';

CREATE VIEW swell_forecast AS
SELECT r.stamp AS issued, (h.value->>'t')::TIMESTAMPTZ AS ts,
       (h.value->>'hs')::DOUBLE AS hs_ft, (h.value->>'tp')::DOUBLE AS tp_s, (h.value->>'dp')::DOUBLE AS dp,
       (h.value->>'sh')::DOUBLE AS swell_ft, (h.value->>'sp')::DOUBLE AS swell_s, (h.value->>'sd')::DOUBLE AS swell_dir,
       (h.value->>'wh')::DOUBLE AS wind_sea_ft
FROM conditions_records r, json_each(r.body->'$.hours') h WHERE r.kind = 'swell';

CREATE VIEW run_check_diffs AS
WITH c AS (
  SELECT c.id, c.upload, u.dwid, c.rider, c.rules, c.app, c.received, c.stats,
         json_object('ts', l.ts, 'distance_km', l.distance_km, 'duration_sec', l.duration_sec, 'avg_speed_kmh', l.avg_speed_kmh, 'max_speed_kmh', l.max_speed_kmh, 'max_speed_1k', l.max_speed_1k, 'max_distance', l.max_distance, 'min_foiling_hr', l.min_foiling_hr, 'avg_foiling_hr', l.avg_foiling_hr, 'longest_segment_distance', l.longest_segment_distance, 'paddle_up_count', l.paddle_up_count, 'distance_to_first_paddle_up', l.distance_to_first_paddle_up, 'distance_on_foil', l.distance_on_foil, 'duration_on_foil', l.duration_on_foil, 'course_sec', l.course_sec, 'course_distance', l.course_distance, 'longest_segment_start', epoch(l.longest_segment_start), 'longest_segment_end', epoch(l.longest_segment_end), 'course_start', epoch(l.course_start), 'course_end', epoch(l.course_end), 'start_pos', l.start_pos::VARCHAR, 'end_pos', l.end_pos::VARCHAR) AS server,
         EXISTS (SELECT 1 FROM run_trims t WHERE t.dwid = u.dwid AND t.reason NOT LIKE 'auto%')
           OR EXISTS (SELECT 1 FROM speed_exclusions e WHERE e.dwid = u.dwid) AS edited
  FROM app_run_checks c
  JOIN app_uploads u ON u.upload = c.upload
  JOIN dwlist l ON l.id = u.dwid
), f AS (
  SELECT c.*, k.stat, c.stats->>k.stat AS phone, c.server->>k.stat AS srv
  FROM c, (SELECT unnest(['ts', 'distance_km', 'duration_sec', 'avg_speed_kmh', 'max_speed_kmh', 'max_speed_1k', 'max_distance', 'min_foiling_hr', 'avg_foiling_hr', 'longest_segment_distance', 'paddle_up_count', 'distance_to_first_paddle_up', 'distance_on_foil', 'duration_on_foil', 'course_sec', 'course_distance', 'longest_segment_start', 'longest_segment_end', 'course_start', 'course_end', 'start_pos', 'end_pos']) AS stat) k
  WHERE json_exists(c.stats, '$.' || k.stat)
)
SELECT id, upload, dwid, rider, rules, app, received, edited, stat, phone, srv AS server
FROM f
WHERE CASE
  WHEN phone IS NULL OR srv IS NULL THEN phone IS DISTINCT FROM srv
  WHEN try_cast(phone AS DOUBLE) IS NOT NULL AND try_cast(srv AS DOUBLE) IS NOT NULL
    THEN abs(phone::DOUBLE - srv::DOUBLE) > 1e-6 + abs(srv::DOUBLE) * 1e-9
  ELSE lower(phone) <> lower(srv)
END;

CREATE VIEW run_health_match AS
SELECT l.id AS dwid, h.* EXCLUDE (rider)
FROM dwlist l
JOIN run_health h ON h.rider = l.rider
  AND coalesce(h.activity, 'paddle') IN ('paddle', 'surf', 'water', 'sail')
  AND h.start_ts < to_timestamp(l.ts + l.duration_sec)
  AND h.end_ts > to_timestamp(l.ts)
QUALIFY row_number() OVER (PARTITION BY l.id ORDER BY
  least(epoch(h.end_ts), l.ts + l.duration_sec) - greatest(epoch(h.start_ts), l.ts) DESC, h.workout) = 1;

CREATE VIEW run_event_state AS (
  SELECT * EXCLUDE (rn) FROM (
    SELECT *, CASE WHEN cmd IN ('going', 'not-going') THEN 'plan'
                   WHEN cmd IN ('went', 'didnt-go', 'clear-outcome') THEN 'outcome' ELSE 'rate' END AS kind,
           row_number() OVER (PARTITION BY device, run,
             CASE WHEN cmd IN ('going', 'not-going') THEN 'plan'
                  WHEN cmd IN ('went', 'didnt-go', 'clear-outcome') THEN 'outcome' ELSE 'rate' END
             ORDER BY seq DESC) AS rn
    FROM run_events)
  WHERE rn = 1
);

COMMIT;
