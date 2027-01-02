begin;

CREATE TABLE dws(
  tsi DOUBLE,
  ts TIMESTAMP WITH TIME ZONE,
  date DATE,
  "time" TIME,
  lat DOUBLE,
  lon DOUBLE,
  speed DOUBLE,
  heading DOUBLE,
  hr INTEGER,
  distance DOUBLE,
  calories DOUBLE,
  nearest_land_lat DOUBLE,
  nearest_land_lon DOUBLE,
  avg_speed_15s DOUBLE,
  avg_speed_1k DOUBLE,
  dwid UUID
);

-- Named launch and landing spots; dwlist.start_pos and end_pos point at
-- id. geom is lon/lat. update-beaches keeps it in step with the sources in beach-sources.txt.
CREATE TABLE beaches(
  id UUID,
  "name" VARCHAR,
  geom GEOMETRY,
  region VARCHAR -- e.g. 'Kihei', 'Maui North Shore'
);

-- Timing lines on beaches (#138): a run from a beach with a start line to
-- a beach with a finish line is timed from the one to the other
-- (run-stats.sql, dwlist.course_*). They're lines in the beach sources,
-- named like "start: Maliko" or "finish: Kahului Harbor, Ka'a" (one line
-- can serve several beaches, or be both, "start, finish: X"); update-beaches
-- keeps this table in step with them, one row per beach and kind. A beach
-- has separate start and finish lines, so a run the other way along the
-- same coast is timed on the other beaches' lines. geom is lon/lat.
CREATE TABLE beach_lines(
  beach UUID, -- beaches.id
  kind VARCHAR, -- 'start' or 'finish'
  "name" VARCHAR, -- the line's name in the source
  geom GEOMETRY
);

-- Routes (dwp #160): a corridor between a left and a right edge (as seen
-- going start to finish) that the apps guide riders to stay inside
-- (#163). A route is known by its finish and a start area, not a start
-- beach, so a run starting in the water or from a nearby beach still
-- picks it up (Pailolo). db/route makes and edits them; publish writes
-- runs/routes.json from them (route_geom.py says what the apps do).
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

-- A route's external track set (#162), e.g. a race's trackers: used only
-- to suggest the route's edges, never shown as anyone's runs. rank and
-- activity come from the set's optional ranks file (null without one).
CREATE TABLE route_tracks(
  route VARCHAR, -- routes.route
  track VARCHAR, -- the set's id for the track, e.g. a bib
  ts TIMESTAMPTZ,
  lat DOUBLE,
  lon DOUBLE
);
CREATE TABLE route_track_ranks(
  route VARCHAR,
  track VARCHAR,
  "rank" INTEGER, -- 1 = best, within its activity
  activity VARCHAR
);

-- A route's edges and centerline: coords is JSON [[lat, lon], ...] from
-- start to finish. source 'suggested' is what db/route suggest made from
-- good tracks; 'drawn' is what someone adjusted by hand (db/route edges),
-- which wins.
CREATE TABLE route_edges(
  route VARCHAR,
  side VARCHAR, -- 'left', 'right' or 'center'
  source VARCHAR, -- 'suggested' or 'drawn'
  coords JSON,
  made_at TIMESTAMPTZ
);

-- What each rider takes part in on the site (published as
-- runs/riders.csv). A rider without a row, or a null flag, is in: hub
-- (listed on downwind.pro's pages), versus (versus.html), compare
-- (compare.html) and together (shown beside other riders on a ride they
-- shared; db/export-lists.sql leaves the rider out of together.csv).
CREATE TABLE riders(
  rider VARCHAR PRIMARY KEY, -- the list of riders: every dwlist.rider is one
  "name" VARCHAR, -- as it's shown (bot !name, dwp #213); null: the username as it is
  hub BOOLEAN,
  versus BOOLEAN,
  compare BOOLEAN,
  together BOOLEAN,
  matrix VARCHAR, -- their Matrix user id (@dustin:sallings.org): the bot imports their GPX files as this rider
  max_hr INTEGER, -- their max heart rate for heart rate zones (bot !maxhr); null = worked out from their runs (db/dwp_publish.py riders_sql)
  track_source VARCHAR -- 'watch' or 'phone': whose positions win when a run is recorded on both (dwp #149, bot/track_merge.py); null = watch
);

-- What riders do on the water (dwp #92/#98), published as
-- runs/activities.csv for the site, the bot and the apps. Adding one is an
-- insert. health is the Health workout word run_health.activity uses
-- (paddle, surf, water, sail). Whether an activity rides a foil is
-- activity_kinds having the 'foil' kind, not a column of its own.
CREATE TABLE activities(
  slug VARCHAR PRIMARY KEY, -- e.g. 'sup_foil'; what dwlist.activity holds
  "name" VARCHAR, -- as the site shows it, e.g. 'SUP foil'
  health VARCHAR
);

-- The kinds of gear there are (dwp #99's gear model builds on these). The
-- apps' Equipment pages show a tab per kind, in rank order, labeled plural
-- (dwp #187): a new kind needs only a row here and its activity_kinds.
CREATE TABLE gear_kinds(
  kind VARCHAR PRIMARY KEY, -- e.g. 'board', 'foil', 'wing'
  "name" VARCHAR,
  plural VARCHAR, -- e.g. 'Foils'; null: name + 's'
  rank INTEGER    -- tab order, low first; null: after the ranked ones
);

-- Which gear kinds each activity takes (e.g. sup_foil: board + foil).
CREATE TABLE activity_kinds(
  activity VARCHAR, -- activities.slug
  kind VARCHAR,     -- gear_kinds.kind
  PRIMARY KEY (activity, kind)
);

-- The first activities and gear kinds, so a database made from this file
-- can import (import.sql checks the activity).
INSERT OR IGNORE INTO gear_kinds (kind, "name", plural, rank) VALUES
  ('board', 'Board', 'Boards', 30),
  ('foil', 'Foil', 'Foils', 10),
  ('tail', 'Tail', 'Tails', 20),
  ('wing', 'Wing', 'Wings', 40),
  ('parawing', 'Parawing', 'Parawings', 50),
  ('kite', 'Kite', 'Kites', 60);

INSERT OR IGNORE INTO activities (slug, "name", health) VALUES
  ('sup_foil', 'SUP foil', 'paddle'),
  ('prone', 'Prone paddle', 'paddle'),
  ('wing', 'Wing', 'sail'),
  ('parawing', 'Parawing', 'sail'),
  ('kite', 'Kite', 'water'),
  ('foildrive', 'Foil drive', 'paddle'),
  ('sup', 'SUP', 'paddle');

INSERT OR IGNORE INTO activity_kinds (activity, kind) VALUES
  ('sup_foil', 'board'),
  ('sup_foil', 'foil'),
  ('sup_foil', 'tail'),
  ('prone', 'board'),
  ('prone', 'foil'),
  ('prone', 'tail'),
  ('wing', 'board'),
  ('wing', 'foil'),
  ('wing', 'tail'),
  ('wing', 'wing'),
  ('parawing', 'board'),
  ('parawing', 'foil'),
  ('parawing', 'tail'),
  ('parawing', 'parawing'),
  ('kite', 'board'),
  ('kite', 'foil'),
  ('kite', 'tail'),
  ('kite', 'kite'),
  ('foildrive', 'board'),
  ('foildrive', 'foil'),
  ('foildrive', 'tail'),
  ('sup', 'board');

-- A piece of gear a rider has (dwp #99): what it is, whose it is, and
-- whether they still ride it. One row per (rider, kind, name); a run links
-- to its gear through run_gear, one row per kind it took. dwlist.board and
-- dwlist.foil are gone: dwlist_resolved exposes board and foil through the
-- joins below, so runs.csv and every reader keep those column names.
CREATE TABLE gear(
  id UUID PRIMARY KEY,
  rider VARCHAR,   -- riders.rider: whose gear this is
  kind VARCHAR,    -- gear_kinds.kind: board, foil, wing, ...
  "name" VARCHAR,  -- as the rider names it, e.g. 'F4 Orca 685'
  retired BOOLEAN, -- true: not riding it any more; runs still link to it
  UNIQUE (rider, kind, "name")
);

CREATE TABLE run_gear(
  dwid UUID,    -- dwlist.id
  gear_id UUID, -- gear.id
  PRIMARY KEY (dwid, gear_id)
);

-- What a piece of gear is for (dwp #117), e.g. a downwind board for
-- sup_foil and prone but not sup: one row per activity. Gear with no rows
-- is for every activity. The apps' gear pickers offer a piece only for its
-- activities; it says nothing about runs (one may still link it). Set by
-- the bot's !gearfor.
CREATE TABLE gear_activities(
  gear_id UUID,      -- gear.id
  activity VARCHAR,  -- activities.slug
  PRIMARY KEY (gear_id, activity)
);

CREATE TABLE dwlist(
  id UUID,
  rider VARCHAR, -- whose run this is: the subdomain, e.g. 'dustin'
  ts DOUBLE, -- originally timestamp_from_1970
  date DATE,
  "time" TIME,
  distance_km DOUBLE,
  duration_sec DOUBLE,
  paused_sec DOUBLE,
  avg_speed_kmh DOUBLE,
  max_speed_kmh DOUBLE,
  "name" VARCHAR,
  description VARCHAR,
  wind_speed_kn DOUBLE,
  wind_direction VARCHAR,
  activity VARCHAR, -- what was ridden: an activities.slug, e.g. 'sup_foil'
  downwind BOOLEAN, -- whether it was a downwinder; only downwinds count toward stats (dwp #98)
  feeling BIGINT,
  training_type BIGINT,
  filename VARCHAR,

  -- computed stats
  start_pos UUID,
  end_pos UUID,
  max_speed_1k double,
  max_distance double, -- max distance to land; null past 60 km (run-stats.sql)
  min_foiling_hr double,
  avg_foiling_hr double,
  longest_segment_distance double,
  longest_segment_start timestamptz,
  longest_segment_end timestamptz,
  paddle_up_count int,
  distance_to_first_paddle_up double,
  -- (No region here: dwlist_resolved's region is the start beach's, dwp #157.)
  distance_on_foil double,
  duration_on_foil double,
  max_hr double, -- only for runs entered by hand (import-manual.sql)
  -- The run's time on its course (#138): from its start beach's start line
  -- to its end beach's finish line (beach_lines), crossing times
  -- interpolated between trackpoints. Null when either beach has no line
  -- or the run didn't cross them in order.
  course_start timestamptz, -- the last start line crossing before course_end
  course_end timestamptz, -- the first finish line crossing after a start crossing
  course_sec double,
  course_distance double -- meters along the track between the two
);

-- start_pos/end_pos are null for a run that didn't start or end near a
-- known beach (run-stats.sql), so its beach names and region are null.
-- board, foil and tail are the run's gear (dwp #99, #140): the name of its
-- board, of its foil and of its foil's tail (stabilizer), null for a run
-- that took none. Each join is one row per
-- run at most (run_gear holds every kind's link, so the kind filter goes
-- in the join itself, not after it -- joining run_gear twice would
-- cross-product the run's board and foil links).
create or replace view dwlist_resolved as
select d.*, bs.name as start_beach, be.name as end_beach, bs.region as region,
       gb.name as board, gf.name as foil, gt.name as tail
from dwlist d
left join beaches bs on bs.id = start_pos
left join beaches be on be.id = end_pos
left join (select rg.dwid, g."name" from run_gear rg join gear g on g.id = rg.gear_id
           where g.kind = 'board'
           qualify row_number() over (partition by rg.dwid order by g.id) = 1) gb
       on gb.dwid = d.id
left join (select rg.dwid, g."name" from run_gear rg join gear g on g.id = rg.gear_id
           where g.kind = 'foil'
           qualify row_number() over (partition by rg.dwid order by g.id) = 1) gf
       on gf.dwid = d.id
left join (select rg.dwid, g."name" from run_gear rg join gear g on g.id = rg.gear_id
           where g.kind = 'tail'
           qualify row_number() over (partition by rg.dwid order by g.id) = 1) gt
       on gt.dwid = d.id
order by date, time;

-- A run's trim: only its trackpoints from start_ts to end_ts count toward
-- its stats and published track (run_points), e.g. to leave out a paddle
-- out to the start. Either end may be null (not trimmed there). One row
-- per run, set by the bot's !trim, or on import where the run starts or
-- ends on land (auto-trim.sql, reason 'auto: on land'); the dws rows are
-- left alone, and deleting the row puts them all back. !trim undo leaves a
-- row with neither end, which trims nothing but keeps auto-trim.sql off.
CREATE TABLE run_trims(
  dwid UUID,
  start_ts TIMESTAMP WITH TIME ZONE,
  end_ts TIMESTAMP WITH TIME ZONE,
  reason VARCHAR,
  added_at TIMESTAMP WITH TIME ZONE
);

-- Trackpoints made up for part of a run that wasn't recorded, e.g. the
-- end of a run whose recording stopped early, drawn from a similar run's
-- path and fitted to where and when the rider landed. They have a place
-- and a time but no speed, heart rate or heading, so they count toward
-- the run's distance and duration but not its speeds, heart rates or time
-- on foil. distance is on the same scale as the run's dws.distance
-- (continuing from its last point). source says where the shape came
-- from. The dws rows are left alone, and deleting a run's rows here puts
-- it back the way it was recorded.
-- What the app that recorded a run saw (db/recorder.py, from the GPX's
-- dwp:recorder block; runs from anything else have none): events (kind
-- start, suspended, relaunched, orphan, app, session, session-failed, session-taken,
-- session-restart, gps, gps-restart, gps-error, thermal, battery, memory,
-- terminate; detail in words) and each GPS gap over 10 s (kind gap, ts to
-- until_ts, beats = heart rate samples the app got in it: some means the
-- app was alive and only GPS was missing). Replaced with the run on
-- re-import.
CREATE TABLE run_recorder(
  dwid UUID,
  ts TIMESTAMP WITH TIME ZONE,
  kind VARCHAR,
  detail VARCHAR,
  until_ts TIMESTAMP WITH TIME ZONE,
  beats INTEGER
);

-- Moments the rider marked as interesting during a run (the watch's
-- Action button drops a timestamped pin): db/recorder.py pins() reads the
-- GPX's <wpt> of type pin. ts is when it was pressed; lat/lon is the fix
-- nearest that time; name is what the watch called it ("Marked 10:42:07").
-- Replaced with the run on re-import.
CREATE TABLE run_pins(
  dwid UUID,
  ts TIMESTAMP WITH TIME ZONE,
  lat DOUBLE,
  lon DOUBLE,
  "name" VARCHAR
);

-- The rider's changes to their pins (dwp #192): a note, a move along the
-- track, a delete, and pins they added afterwards. One row per pin, its
-- state now (the edit log, app_edits, has each change). pin is a recorded
-- pin's id, the epoch milliseconds of its run_pins.ts, or an added pin's
-- id (a UUID its device made). at is the recorded pin's time, null for an
-- added pin. ts is when along the track it is now and lat/lon where:
-- for a moved recorded pin the trackpoint nearest ts, for an added pin
-- wherever the rider put it; null ts/lat/lon = as recorded. Kept through
-- a re-import (carried to the new run) and a split or join (following
-- coalesce(at, ts)), deleted with the run.
CREATE TABLE pin_edits(
  dwid UUID,
  pin VARCHAR,
  "at" TIMESTAMP WITH TIME ZONE,
  ts TIMESTAMP WITH TIME ZONE,
  lat DOUBLE,
  lon DOUBLE,
  note VARCHAR,
  deleted BOOLEAN,
  edited_at TIMESTAMP WITH TIME ZONE,
  edited_by VARCHAR,
  -- The pin's icon (one emoji), null for 📍 (the coordinator offered
  -- this 2026-12-26, Dustin 👍).
  icon VARCHAR,
  -- More about it than its title (note): what a map app shows on a tap
  -- (Dustin chose title + description, 2026-12-26).
  description VARCHAR,
  -- An added pin that sits on the track (Dustin 2026-12-26: be explicit):
  -- its lat/lon is the trackpoint nearest ts, kept there as a recorded
  -- pin's is; false or null = wherever the rider put it, time set apart.
  -- Recorded pins are always on the track.
  on_track BOOLEAN
);

-- A run's pins as the rider wants them shown (dwp #192): the recorded ones
-- with their edits, less those deleted, and the ones they added.
CREATE VIEW run_pins_shown AS
SELECT p.dwid, epoch_ms(p.ts)::VARCHAR AS pin, coalesce(e.ts, p.ts) AS ts,
       coalesce(e.lat, p.lat) AS lat, coalesce(e.lon, p.lon) AS lon, p."name", e.note,
       coalesce(e.ts <> p.ts, false) AS moved, false AS added, e.icon, e.description, true AS on_track
FROM run_pins p
LEFT JOIN pin_edits e ON e.dwid = p.dwid AND e.pin = epoch_ms(p.ts)::VARCHAR
WHERE NOT coalesce(e.deleted, false)
UNION ALL
SELECT e.dwid, e.pin, e.ts, e.lat, e.lon, NULL::VARCHAR AS "name", e.note, false AS moved, true AS added, e.icon, e.description,
       coalesce(e.on_track, false) AS on_track
FROM pin_edits e
WHERE e."at" IS NULL AND NOT coalesce(e.deleted, false);

CREATE TABLE synth_points(
  dwid UUID,
  tsi DOUBLE,
  ts TIMESTAMP WITH TIME ZONE,
  date DATE,
  "time" TIME,
  lat DOUBLE,
  lon DOUBLE,
  distance DOUBLE,
  source VARCHAR,
  added_at TIMESTAMP WITH TIME ZONE
);

-- The trackpoints that count: dws within each run's trim, plus its
-- synth_points (synthetic = true, with null speed, hr and so on), with
-- distance counted from the run's first point (a trimmed start, or a
-- !split's second half, would otherwise start part way). Everything that
-- computes run stats (run-stats.sql and the views below) or publishes
-- tracks reads this instead of dws.
create or replace view run_points as
with p as (
  select d.*, false as synthetic
  from dws d
  left join run_trims t on t.dwid = d.dwid
  where (t.start_ts is null or d.ts >= t.start_ts)
    and (t.end_ts is null or d.ts <= t.end_ts)
  union all by name
  select s.* exclude (source, added_at), true as synthetic
  from synth_points s
)
select p.* replace (
  p.distance - first_value(p.distance) over (partition by p.dwid order by p.ts) as distance)
from p;

-- Trackpoints whose speed must not count toward a run's top speed
-- (dwlist.max_speed_kmh), added by the bot's !glitch. The dws row itself
-- is left alone; deleting the exclusion puts it back.
CREATE TABLE speed_exclusions(
  dwid UUID,
  ts TIMESTAMP WITH TIME ZONE, -- the dws point's ts
  speed DOUBLE, -- its speed, for the record
  reason VARCHAR,
  added_at TIMESTAMP WITH TIME ZONE
);

-- Each run's top speed: the fastest trackpoint not in speed_exclusions
-- and not a lone spike, i.e. at most 6 km/h above the fastest other point
-- within 2 s of it. run-stats.sql and !glitch set dwlist.max_speed_kmh from it.
create or replace view run_top_speed as
with p as (
  select d.dwid, d.speed,
    max(d.speed) over (partition by d.dwid order by d.ts
      range between interval 2 seconds preceding and interval 2 seconds following
      exclude current row) as near
  from run_points d
  anti join speed_exclusions e on e.dwid = d.dwid and e.ts = d.ts
)
select dwid, max(speed) as max_speed_kmh
from p
where near is null or speed <= near + 6
group by dwid;

-- Each run's foiling heart rate (dwlist.min_foiling_hr, avg_foiling_hr):
-- trackpoints over 15 km/h, skipping stale readings. A watch can hold its
-- last heart rate through a paddle-up and then jump to the real one, so a
-- stretch of one unchanged value followed by a rise of 25 bpm or more is
-- left out. run-stats.sql sets dwlist from it. Points sharing a timestamp
-- are taken in hr, speed order, so the answer doesn't change run to run.
create or replace view run_foiling_hr as
with h as (
  select dwid, ts, speed, hr,
    hr is distinct from lag(hr) over w as starts,
    lead(hr) over w as after
  from run_points
  where hr is not null
  window w as (partition by dwid order by ts, hr, speed)
), g as (
  select *, sum(starts::int) over (partition by dwid order by ts, hr, speed
    rows between unbounded preceding and current row) as held
  from h
), n as (
  -- one chain of windows over run_points (no self-join), so a filter on
  -- dwid reaches all of it: next_hr is the reading after the stretch.
  select *, last_value(after) over (partition by dwid, held order by ts, hr, speed
    rows between unbounded preceding and unbounded following) as next_hr
  from g
)
select dwid, min(hr) as min_hr, avg(hr) as avg_hr
from n
where speed > 15 and (next_hr is null or next_hr < hr + 25)
group by dwid;


-- Cam readings, one row per watcher reading (db/cam-ingest, from
-- db/cams/cam_motion.py's motion.jsonl). day is the Hawaii day. A
-- reading the watcher skipped has only skipped set. Fields the watcher
-- adds later need a column here before cam-ingest keeps them.
CREATE TABLE cam_motion(
  site VARCHAR,
  ts TIMESTAMP WITH TIME ZONE,
  day DATE,
  dx DOUBLE, -- px/s, < 0 is right to left in the picture
  dy DOUBLE, -- px/s, > 0 is toward the beach
  "left" DOUBLE, -- share of moving water going left
  "right" DOUBLE,
  pairs INTEGER, -- frame pairs measured
  seconds DOUBLE, -- clip length
  whitecaps INTEGER, -- patches (db/cams/whitecaps.py)
  skipped VARCHAR -- why there was no measurement, e.g. 'kihei light'
);

-- Cam images: the image manifest. key is the object in the CDN bucket,
-- cams/site=<site>/day=<day>/<stamp>-<kind>.jpg; file is null once
-- cam-ingest has put it in S3 from the host that took it, and in older
-- rows the local copy publish uploads it from (not published).
CREATE TABLE cam_images(
  site VARCHAR,
  ts TIMESTAMP WITH TIME ZONE,
  day DATE,
  kind VARCHAR, -- flow (arrow overlay), frame, ...
  key VARCHAR,
  bytes BIGINT,
  file VARCHAR
);

-- NDBC standard meteorological readings, one row per buoy report
-- (db/swell/stdmet.sql, from swell/collect): significant wave height in
-- meters, dominant period in seconds, mean wave direction in degrees true,
-- water temperature in °C. day is the Hawaii day of ts. Older than the
-- other tables (it came from the zig importer); recorded here as it is.
CREATE TABLE swell(
  site VARCHAR, -- pauwela, waimea, barbers_point, ...
  ts TIMESTAMP WITH TIME ZONE,
  day DATE,
  wave_height DOUBLE,
  wave_period DOUBLE,
  wave_direction SMALLINT,
  water_temp DOUBLE
);

-- NDBC's primary wave observation plus frequency-band components derived from
-- the corresponding directional spectrum. Rank 1 is the standard
-- meteorological observation; subsequent ranks are distinct wave systems.

CREATE TABLE swell_partition(
  site VARCHAR,
  ts TIMESTAMP WITH TIME ZONE,
  day DATE,
  rank INTEGER,      -- 1 = NDBC primary observation; 2+ = spectral components
  period DOUBLE,     -- NDBC dominant or energy-weighted component period, seconds
  direction DOUBLE,  -- NDBC mean or energy-weighted component direction, degrees true
  spread DOUBLE,     -- null for rank 1; r1 for spectral components
  height DOUBLE,     -- meters; significant height or Hs-style component height
  energy DOUBLE,     -- kJ/m^2, derived from the reported height or component m0
  -- Approximates Surfline's displayed "kJ" figure: the sum, across every
  -- detected wave system in this reading, of single-wave energy
  -- (rho*g*H^2/8 -- note /8, not the statistical Hs/16 form `energy` above
  -- uses) times deep-water wavelength L = g*T^2/(2*pi). Reverse-engineered
  -- against ~12 real Surfline readings spanning 8-14s periods and 1-6
  -- components each -- not Surfline's actual (undocumented) formula, just
  -- the closest match found so far. Computed once per (site, ts) in
  -- update.sql and repeated across every rank row for that reading, so
  -- consumers (the swells_text view, the web UI) don't each recompute it.
  surfline_kj DOUBLE
);

-- Raw per-frequency-bin spectral readings (data_spec/swdir/swr1, joined),
-- captured before any banding/derivation. NDBC only keeps ~45 days of these
-- source files, so this is what lets swell_partition's bands/formulas be
-- recomputed later for whatever window has already been captured, without
-- needing to re-derive everything from scratch every time the logic changes.
CREATE TABLE swell_spectrum(
  site VARCHAR,
  ts TIMESTAMP WITH TIME ZONE,
  freq DOUBLE,       -- Hz
  energy DOUBLE,     -- m^2/Hz, raw NDBC spectral density (data_spec)
  direction DOUBLE,  -- degrees true, alpha1 (swdir)
  r1 DOUBLE          -- 0-1, first normalized polar coefficient (swr1); higher = narrower/more confident direction
);

-- One line per buoy reading, its wave systems as text.
CREATE VIEW swells_text AS (
select
  site, ts,
  string_agg(
    printf(
      '%.1f'' @ %.1fs - %d° (%.2fm, %.2f kJ/m²)',
      height * 3.28,
      period,
      direction::int,
      height,
      energy
    ),
    ', ' order by rank
  ) as swells,
  any_value(surfline_kj) as surfline_kj
from swell_partition
group by all
);

-- Station wind, every weather/+ reading (kn, direction from, degrees),
-- copied from bee1's InfluxDB by db/wind-ingest with the buoy job. day is
-- the Hawaii day of ts.
CREATE TABLE wind(
  site VARCHAR, -- kihei, hookipa, wailea, ...
  ts TIMESTAMP WITH TIME ZONE,
  day DATE,
  wavg DOUBLE,
  wdir DOUBLE,
  wgust DOUBLE,
  wlull DOUBLE
);

-- Wind forecasts for the stations' cells (db/forecast-ingest), kept so they
-- can be scored against what the station then saw. site is the station the
-- cell stands in for (kihei, hookipa); model is Open-Meteo's model name or
-- pacioos_wrf_mo. Live rows have issued, the model's run time (for PacIOOS,
-- when it was fetched); backfilled rows (Previous Runs API) have issued null
-- and lead_days, how many days before ts the forecast was made. day is the
-- Hawaii day of ts.
CREATE TABLE wind_forecast(
  site VARCHAR,
  model VARCHAR,
  issued TIMESTAMP WITH TIME ZONE,
  lead_days INTEGER,
  ts TIMESTAMP WITH TIME ZONE,
  day DATE,
  wavg DOUBLE, -- kn
  wdir DOUBLE  -- degrees, from
);

-- PacIOOS's modeled ocean surface current (ROMS, ~4 km, 3-hourly) for
-- every ocean cell in the boxes along the Kīhei and north shore runs
-- (db/current-ingest, dwp #238). area is the box (kihei, north); model is
-- roms_hiig (forecast: issued is when that value was first seen) or
-- roms_hiig_assim (hindcast, issued null). u and v are knots toward east and
-- north, the way the water moves. day is the Hawaii day of ts.
CREATE TABLE ocean_current(
  area VARCHAR,
  model VARCHAR,
  issued TIMESTAMP WITH TIME ZONE,
  ts TIMESTAMP WITH TIME ZONE,
  day DATE,
  lat DOUBLE,
  lon DOUBLE,
  u DOUBLE,
  v DOUBLE
);

-- Each run's ocean current (dwp #240), from ocean_current by
-- db/current-ingest: per moving minute of the track, the nearest model cell
-- (within ~6 km), its current interpolated between the 3-hourly steps
-- (settled hindcast where there is one, else the newest forecast), split
-- into the part along the direction of travel and the part across it.
-- label is 'with' (along_kn >= 0.2), 'against' (<= -0.2) or 'slack'; null
-- with the numbers when no minute had a cell (a run elsewhere, or before
-- the data). final: all from the hindcast, so it won't change; rows that
-- aren't are worked out again once the hindcast covers the run.
CREATE TABLE run_current(
  dwid UUID,
  label VARCHAR,
  along_kn DOUBLE,  -- mean current along the direction of travel: + with the run, - against
  cross_kn DOUBLE,  -- mean size of the current across it
  speed_kn DOUBLE,  -- mean current speed
  minutes INTEGER,  -- moving minutes that had a model cell
  final BOOLEAN,
  computed_at TIMESTAMP WITH TIME ZONE
);

-- run_current's minutes (dwp #241), for the run page's line: each moving
-- minute's current along (+ with, - against) and across the direction of
-- travel, and whether it came from the hindcast. Published per run as
-- runs/rider=<rider>/dwid=<id>/current.csv.
CREATE TABLE run_current_minutes(
  dwid UUID,
  ts TIMESTAMP WITH TIME ZONE,
  along_kn DOUBLE,
  cross_kn DOUBLE,
  hind BOOLEAN,
  u_kn DOUBLE,  -- the current itself, knots toward east and north (#257)
  v_kn DOUBLE
);

-- The model's cells around each run (#257), for the maps' Model current
-- layer: every cell within ~9 km of its moving minutes at each 3-hourly step
-- from before its start to after its end. u_kn and v_kn are knots toward east
-- and north; hind as in run_current_minutes. Published per run as
-- runs/rider=<rider>/dwid=<id>/current_grid.csv.
CREATE TABLE run_current_grid(
  dwid UUID,
  ts TIMESTAMP WITH TIME ZONE,
  lat DOUBLE,
  lon DOUBLE,
  u_kn DOUBLE,
  v_kn DOUBLE,
  hind BOOLEAN
);

-- The newest ocean current forecast along each run's route (dwp #241), for
-- the Kīhei and Maliko pages: the mean over the route's model cells of the
-- part along the run's heading (Kīhei 170°, Maliko to Kahului 280°) and the
-- size of the part across it. Published per site and day like wind_forecast.
CREATE OR REPLACE VIEW current_forecast AS
with r(site, heading, la0, la1, lo0, lo1) as (
  values ('kihei', 170, 20.66, 20.80, -156.50, -156.43),
         ('maliko', 280, 20.92, 20.98, -156.46, -156.28)
),
f as (
  select lat, lon, ts, arg_max(u, issued) as u, arg_max(v, issued) as v
  from ocean_current where model = 'roms_hiig' group by all
)
select r.site, f.ts, (f.ts at time zone 'Pacific/Honolulu')::date as day,
       round(avg(f.u * sin(radians(r.heading)) + f.v * cos(radians(r.heading))), 2) as along_kn,
       round(avg(abs(f.u * cos(radians(r.heading)) - f.v * sin(radians(r.heading)))), 2) as cross_kn
from f join r on f.lat between r.la0 and r.la1 and f.lon between r.lo0 and r.lo1
group by all;

-- What publish (dwp_publish.py) has put in S3, one row per object: key
-- under the bucket, sha256 of the uncompressed CSV, size in S3, the JSON
-- list of headers it went up with, the fingerprint of the database rows it was
-- made from (null for lists and images), and when.
CREATE TABLE publish_manifest(
  key VARCHAR,
  sha256 VARCHAR,
  size BIGINT,
  headers VARCHAR,
  fingerprint VARCHAR,
  uploaded_at TIMESTAMP WITH TIME ZONE
);

-- The watch and phone apps' run plans and ratings (live/run_events.py),
-- copied from dwp-api's SQLite log on aws1 by db/run-events-sync. One row
-- per event as the server stored it; id is the log's order (the sync reads
-- after max(id)). device is a hash of the device's key, not a rider.
-- run is "YYYY-MM-DD/<spot>/HH" (HST day, spot, start hour).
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

-- Every edit to a rider's runs and gear from the apps and the site (dwp
-- #175), as dwp-api keeps it on aws1 and the bot settled it: copied by
-- db/run-events-sync, an edit replacing its row as it changes.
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

-- App uploads (dwp-api's /app/uploads) this database has imported, one row
-- per upload, written by the bot as each one imports (bot/phone_uploads.py).
-- dwp-api keeps an imported upload's GPX, and the bot, when it
-- starts, imports again any of those with no row here: the database lost
-- it, by moving between pitrick and the standby or by an older copy taking
-- over (dwp #123). A row outlives its run: one deleted, split or replaced
-- since stays gone. dwid is the run the import made (null if the bot couldn't
-- tell).
CREATE TABLE app_uploads(
  upload VARCHAR PRIMARY KEY,  -- dwp-api's upload id (the app's UUID)
  rider VARCHAR,
  dwid UUID,
  imported_at TIMESTAMP WITH TIME ZONE
);

-- GPX files sent to the bot's room (alone or in a zip) this database has
-- imported, one row per file, written by the bot as each imports
-- (bot/originals.py). The bot keeps every file it imports in a private S3
-- archive; when it starts, it imports again any archived room file with no
-- row here and no run (dwp #123). A row outlives its run. dwid is the run
-- the import made (null if the bot couldn't tell).
CREATE TABLE matrix_imports(
  sha256 VARCHAR PRIMARY KEY,  -- the file's, hex
  rider VARCHAR,
  dwid UUID,
  imported_at TIMESTAMP WITH TIME ZONE
);

-- The apps' devices as dwp-api knows them, replaced on each
-- db/run-events-sync: the rider a device is linked to (the bot's !link; a
-- rider's devices count once), a name it claimed and is waiting on, and
-- whether it's hidden from the public counts (!hide). Join run_events on
-- device for a rider's plans and ratings.
CREATE TABLE rider_devices(
  device VARCHAR PRIMARY KEY,
  rider VARCHAR,    -- riders.rider, once linked
  claim VARCHAR,    -- the name the app asked for, until linked or refused
  refused VARCHAR,  -- a claim that was turned down
  hidden BOOLEAN,
  note VARCHAR,
  changed TIMESTAMP WITH TIME ZONE,
  vouched_by VARCHAR,  -- the phone whose link this watch follows
  kind VARCHAR,        -- browser or cli; null for an app
  model VARCHAR,       -- model, OS and app version the device gave when it asked for a name
  os VARCHAR,
  ver VARCHAR,
  seen TIMESTAMP WITH TIME ZONE,  -- its latest signed call to dwp-api
  agent VARCHAR        -- that call's User-Agent: app and build (iOS, Android), or browser
);

-- A named set of riders who hear about each other's going, start, end and
-- messages, copied from dwp-api (aws1) on each db/run-events-sync. dwp-api
-- is what decides who is told; this is here so the warehouse can answer it.
-- A crew is a name and a roster: what anyone hears about in it is said by
-- each rider on their own membership, and what a rider hears is the any of
-- those memberships -- dwp-api folds them with a semigroup whose <> is "any",
-- so a crew can add to a device's own switches but never take away from them.
-- A crew with nobody in it says nothing, so the sync rebuilds this table from
-- the membership rows rather than being sent it.
CREATE TABLE crews(
  id UUID PRIMARY KEY, -- what crew_members points at; the name is not the key
  "name" VARCHAR NOT NULL -- as the site shows it
);

-- Who's in a crew, and what that rider wants to hear about in it. A rider can
-- be in several crews, each with its own say.
-- The flags are the log's own words, 'ignore' or 'notify', not the booleans
-- the rest of this file keeps: this is the half of it people query, and a
-- warehouse of 1s and 0s is what the named type in dwp-api is here to end.
CREATE TABLE crew_members(
  crew UUID,     -- crews.id
  rider VARCHAR, -- riders.rider
  going VARCHAR,   -- ignore | notify: a rider saying they're going (or not going) to a run
  started VARCHAR, -- ignore | notify: a rider starting a run
  ended VARCHAR,   -- ignore | notify: a run finishing, or going quiet
  messages VARCHAR,-- ignore | notify: quick messages from a rider in the crew
  help VARCHAR,    -- ignore | notify: a rider in the crew asking for help (Need help); notify unless turned off
  runs VARCHAR,    -- downwind | all: which of the crew's runs that rider hears about (dwp #116)
  activities VARCHAR[], -- the activities (activities.slug) they hear about; null: any
  PRIMARY KEY(crew, rider)
);

-- Health extras per workout from the phone apps (live/app_health.py,
-- synced by db/run-events-sync): what Apple Health / Health Connect knows
-- that a GPX doesn't, some of it only after the run. Keyed by the
-- workout, not the run: run_health_match finds each run's.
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

-- Each run's health extras: the rider's workout that overlaps it most.
CREATE VIEW run_health_match AS
SELECT l.id AS dwid, h.* EXCLUDE (rider)
FROM dwlist l
JOIN run_health h ON h.rider = l.rider
  AND coalesce(h.activity, 'paddle') IN ('paddle', 'surf', 'water', 'sail')
  AND h.start_ts < to_timestamp(l.ts + l.duration_sec)
  AND h.end_ts > to_timestamp(l.ts)
QUALIFY row_number() OVER (PARTITION BY l.id ORDER BY
  least(epoch(h.end_ts), l.ts + l.duration_sec) - greatest(epoch(h.start_ts), l.ts) DESC, h.workout) = 1;

-- Each device's latest state per run: plan (going/not-going), outcome
-- (went/didnt-go) and rating, as the apps' counts see them. A latest
-- clear-outcome / clear-rate means they took it back: nothing of that kind.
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

commit;

-- The rest of dwp-api's log on aws1 (dwp #179), copied by run-events-sync
-- from GET /backend/table/<name> (api/src/Store/Dump.hs). Columns mirror
-- dwp-api's own; times are the server's clock unless the column says the
-- device's. dwp-api keeps them as epoch seconds (REAL); the sync pages by
-- them a microsecond early, since a TIMESTAMPTZ holds microseconds. Left
-- out on purpose: push tokens, replays of runs already stored, queues, and
-- the GPX itself (kept in the originals archive).

-- Live runs as the apps sent them (dwp #181): every session, escorts
-- included, with its points and quick messages.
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
  activity VARCHAR,        -- the activity the app said the run is (activities.slug, dwp #116); null: it didn't say
  changed TIMESTAMPTZ,     -- dwp-api's last write of it; the sync pages by it
  emoji VARCHAR,           -- the rider's map emoji, as the app sent it
  stopped TIMESTAMPTZ      -- when an admin ended it (bot !end, !ban): more from it was refused (dwp #199)
);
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
CREATE TABLE live_messages(
  session VARCHAR,
  id VARCHAR,
  t TIMESTAMPTZ,           -- when it was sent, the device's clock
  text VARCHAR,
  urgent BOOLEAN,          -- alerts everyone, stays on the map
  received TIMESTAMPTZ,
  stored TIMESTAMPTZ,      -- when dwp-api wrote it (server clock): what the sync pages by
  extra JSON,              -- its look (emoji, color, ack); null: an older app's, shown as a gray 💬
  PRIMARY KEY (session, id)
);

-- An escort's hints to its riders (dwp #164, #171): its own messages, places
-- to go or avoid, as dwp-api took them (dwp #209). session is the escort's.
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

-- A rider's device took a hint to show (got), or the rider acknowledged it
-- (acked) (dwp #171, #209). session is the rider's; hint is live_hints.id.
CREATE TABLE live_hint_receipts(
  session VARCHAR,
  hint VARCHAR,
  state VARCHAR,           -- got or acked
  said_at TIMESTAMPTZ,     -- server clock: when the device said so
  stored TIMESTAMPTZ,      -- when dwp-api wrote it (server clock): what the sync pages by
  PRIMARY KEY (session, hint, state)
);

-- App uploads in every state (dwp #183), as dwp-api has them; app_uploads
-- records which imported, as what.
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

-- Each device's signed calls by path and User-Agent (dwp #185): app builds over time.
CREATE TABLE device_calls(
  device VARCHAR,
  path VARCHAR,
  agent VARCHAR,
  first TIMESTAMP WITH TIME ZONE,
  last TIMESTAMP WITH TIME ZONE,
  n BIGINT,
  PRIMARY KEY (device, path, agent)
);

-- The units each person reads numbers in (dwp #255, dwp-api display_units):
-- kind 'rider' for a linked person's own, 'device' for a device group's
-- before it was linked (owner the device that holds it).
CREATE TABLE app_display_units(
  kind VARCHAR,
  owner VARCHAR,
  units JSON,              -- {wind, speed, distance, temperature, height, clock, date}
  changed TIMESTAMPTZ,
  PRIMARY KEY (kind, owner)
);

-- Data exports the apps asked for (dwp #185), without the push token.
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

-- Live run notifications (dwp #185): who signed up for what (no token),
-- the "tell me when close" asks, and what was sent. Rows dwp-api drops
-- stay here.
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
  unregistered_help BOOLEAN, -- Need help from unregistered riders; null: as help (set by an older app)
  runs VARCHAR,            -- downwind | all, for "any registered user" (dwp #116)
  activities VARCHAR[],    -- null: any
  unregistered_runs VARCHAR,
  unregistered_activities VARCHAR[],
  conditions_kihei INTEGER, -- conditions alerts wanted from this level up (dwp #139): 0 off, 1 worth considering, 2 looking good, 3 really good
  conditions_ns INTEGER     -- the same, for the north shore
);
CREATE TABLE push_asks(
  device VARCHAR,
  rider VARCHAR,
  minutes INTEGER,
  day DATE,                -- HST date a today-only ask is for; null: every run
  fired DATE,              -- HST date a today-only ask was used
  PRIMARY KEY (device, rider, minutes)
);
CREATE TABLE push_sent(
  session VARCHAR,         -- a live session, or plan:<run>:<rider or device>
  kind VARCHAR,            -- started, ended, message:<id>, plan:<event id>, ...
  sent_at TIMESTAMPTZ,     -- dwp-api's at (a reserved word here)
  sent INTEGER,            -- devices it went to (0: skipped)
  PRIMARY KEY (session, kind)
);

-- What the conditions services on aws1 made (dwp #182, #184), through
-- What the phones computed of their runs before the server had them (dwp
-- #195, dwp-api's run_checks): LocalRun's stats from the upload's GPX with
-- runs/run-rules.json version `rules`, keyed as runs.json (times epoch
-- seconds, start_pos/end_pos beach ids). run_check_diffs sets them beside
-- the run the upload became.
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
-- Every admin change from the apps' admin controls or the bot's !admin
-- (dwp-api admin_log, api/src/API/Admin.hs): admin is the admin rider (or
-- the bot's sender; dwp-api's "by"), device none from the bot, args the op's
-- fields as JSON, refused why it was turned down (null: done).
CREATE TABLE app_admin_log(
  id BIGINT PRIMARY KEY,   -- dwp-api's; the sync pages by it
  logged TIMESTAMPTZ,      -- dwp-api's clock (its "at")
  admin VARCHAR,
  device VARCHAR,
  op VARCHAR,              -- push, hide, unhide, quiet, unquiet, refuse, ban, unban, end, link, admin-add, admin-remove
  args JSON,
  refused VARCHAR
);
-- Who's an admin now: each rider's latest admin-add or admin-remove that went through.
CREATE VIEW app_admins AS
SELECT rider, admin AS added_by, logged AS added_at
FROM (
  SELECT args->>'rider' AS rider, op, admin, logged,
         row_number() OVER (PARTITION BY args->>'rider' ORDER BY id DESC) AS n
  FROM app_admin_log
  WHERE op IN ('admin-add', 'admin-remove') AND refused IS NULL
)
WHERE n = 1 AND op = 'admin-add';
-- Every stat a phone sent that isn't what the database has for the run
-- (numbers within the corpus's tolerance, 1e-6 + 1e-9 relative, are the
-- same). edited: the run was trimmed by hand or had readings dropped since,
-- which the phone didn't know of, so a difference there may be explained.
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

-- dwp-api's records: every run rating round (with the features, caps and
-- model scores behind it), each change of the Maui surf alerts, and every
-- swell forecast off Pauwela. body is the JSON as sent.
CREATE TABLE conditions_records(
  id BIGINT PRIMARY KEY,   -- dwp-api's
  kind VARCHAR,            -- rating, alerts, swell
  stamp TIMESTAMPTZ,       -- the service's own stamp
  received TIMESTAMPTZ,    -- when dwp-api stored it; the sync pages by it
  body JSON
);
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

-- dwp #265: watch motion captures (dwp #235), from dwp-api's staging by
-- db/motion-sync. A capture is one run's raw motion from the watch, 200 Hz
-- device motion in the watch's own axes (apps/apple/DwpFeed/Sources/
-- DwpFeed/MotionLog.swift): user acceleration and gravity in g, rotation
-- rate in rad/s. upload is the run's app upload id (app_upload_log.id).
CREATE TABLE IF NOT EXISTS motion_captures(
  upload VARCHAR PRIMARY KEY,
  rider VARCHAR,
  device VARCHAR,          -- the device that sent it (the phone, for a watch run)
  bytes BIGINT,            -- the gzipped CSV's size
  samples BIGINT,
  first_ts TIMESTAMPTZ,
  last_ts TIMESTAMPTZ,
  offered TIMESTAMPTZ,     -- dwp-api's clock
  complete TIMESTAMPTZ,
  loaded TIMESTAMPTZ       -- when motion-sync took it
);
CREATE TABLE IF NOT EXISTS motion_samples(
  upload VARCHAR,
  t_ms BIGINT,             -- epoch milliseconds
  ax FLOAT, ay FLOAT, az FLOAT,   -- user acceleration (g), gravity taken out
  gx FLOAT, gy FLOAT, gz FLOAT,   -- gravity (g): which way the watch faces
  rx FLOAT, ry FLOAT, rz FLOAT    -- rotation rate (rad/s)
);
