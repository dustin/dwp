use dwp;

-- No spatial here: nearest land, the 1 km average and the beach shapes are
-- worked out by the importer (dwp_publish.import_sql), so a spatial
-- extension problem can't stop an import.

begin;

-- The CSV path, rider and foil come from the environment; add-run sets
-- them. DWP_RIDER is whose run this is (dwlist.rider); everything
-- below that looks at existing runs only looks at that rider's.
SET VARIABLE rider = CASE
  WHEN coalesce(getenv('DWP_RIDER'), '') = ''
    THEN error('set DWP_RIDER to the rider, e.g. DWP_RIDER=dustin')
  -- The riders table is the list of riders: add a row there first.
  WHEN NOT EXISTS (SELECT 1 FROM riders WHERE rider = getenv('DWP_RIDER'))
    THEN error('no rider ' || getenv('DWP_RIDER') || ' in the riders table; add them first')
  ELSE getenv('DWP_RIDER')
END;
SET VARIABLE csv_path = coalesce(nullif(getenv('DWP_CSV'), ''), '/tmp/activity.csv');
SET VARIABLE tz = 'Pacific/Honolulu';
-- DWP_ACTIVITY if given (add-run works it out from --activity or the
-- GPX's <type>, and turns the apps' "sup" into sup_foil), else a SUP foil:
-- every import is a SUP foil downwind unless it says otherwise (dwp #98).
-- The slug is taken as given, so 'sup' here is SUP without a foil.
SET VARIABLE activity = coalesce(nullif(lower(getenv('DWP_ACTIVITY')), ''), 'sup_foil');
SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM activities WHERE slug = getvariable('activity'))
  THEN error('no activity ' || getvariable('activity') || ' in the activities table; '
             || 'add-run --activity names one') END;
-- The gear kinds the activity takes (activity_kinds): no board or foil is
-- looked up for one that doesn't take it, e.g. no foil for sup.
SET VARIABLE takes_board = EXISTS (SELECT 1 FROM activity_kinds
  WHERE activity = getvariable('activity') AND kind = 'board');
SET VARIABLE takes_foil = EXISTS (SELECT 1 FROM activity_kinds
  WHERE activity = getvariable('activity') AND kind = 'foil');
-- DWP_DOWNWIND=0 (add-run --not-downwind) says it wasn't a downwinder;
-- only downwinds count toward stats.
SET VARIABLE downwind = coalesce(getenv('DWP_DOWNWIND'), '') <> '0';
-- DWP_BOARD if given, else the board on the rider's latest run of the
-- same activity (their gear, dwp #99); none with DWP_NO_BOARD (the app's
-- "unspecified", to be set later), and none looked up for an activity
-- without a board.
SET VARIABLE board = CASE WHEN coalesce(getenv('DWP_NO_BOARD'), '') = '' THEN coalesce(
  nullif(getenv('DWP_BOARD'), ''),
  CASE WHEN getvariable('takes_board') THEN
    (SELECT g."name" FROM dwlist l
       JOIN run_gear rg ON rg.dwid = l.id
       JOIN gear g ON g.id = rg.gear_id
      WHERE g.kind = 'board' AND g.rider = getvariable('rider')
        AND l.activity = getvariable('activity')
      ORDER BY l.ts DESC LIMIT 1)
  END) END;

-- Resolve DWP_FOIL (any case-insensitive piece of a foil name, e.g. 688)
-- to the one foil of the rider's it names (the gear table, dwp #99). An
-- exact name always wins. With DWP_NEW_FOIL set, DWP_FOIL is a foil not
-- used before, taken as is. Without DWP_FOIL, the foil is left NULL here
-- and filled in once the start beach is known: the rider's foil on their
-- latest run from that beach. With DWP_NO_FOIL (the app's "unspecified")
-- the run has none, to be set later.
SET VARIABLE foil = (
  WITH known AS (SELECT "name" FROM gear
                 WHERE kind = 'foil' AND rider = getvariable('rider')),
  hits AS (
    SELECT "name" FROM known
    WHERE contains(lower("name"), lower(getenv('DWP_FOIL')))
    QUALIFY NOT bool_or(lower("name") = lower(getenv('DWP_FOIL'))) OVER ()
         OR lower("name") = lower(getenv('DWP_FOIL'))
  )
  SELECT CASE
    WHEN coalesce(getenv('DWP_FOIL'), '') = '' THEN NULL
    WHEN coalesce(getenv('DWP_NEW_FOIL'), '') <> '' THEN getenv('DWP_FOIL')
    WHEN count(*) = 1 THEN any_value("name")
    WHEN count(*) = 0
      THEN error('no foil matches ''' || getenv('DWP_FOIL')
                 || ''' (add-run --new-foil to add one)')
    ELSE error('''' || getenv('DWP_FOIL') || ''' matches more than one foil: '
               || string_agg("name", ', ' ORDER BY "name"))
  END
  FROM hits
);

-- All filtering happens in gpx_filter.py; speed_final_kmh,
-- lat_filtered/lon_filtered, and distance_cumulative_m are
-- already the values to trust, so nothing is re-derived here.
CREATE TEMP TABLE run_points AS
SELECT
  time_utc::TIMESTAMPTZ                                          AS ts,
  epoch(time_utc::TIMESTAMPTZ)                                   AS tsi,
  (time_utc::TIMESTAMPTZ AT TIME ZONE getvariable('tz'))::DATE   AS date,
  (time_utc::TIMESTAMPTZ AT TIME ZONE getvariable('tz'))::TIME   AS time,
  lat_filtered                                                    AS lat,
  lon_filtered                                                    AS lon,
  speed_final_kmh                                                 AS speed,
  NULL::DOUBLE                                                    AS heading,      -- still not present in the source data
  hr,
  NULL::DOUBLE                                                    AS distance_orig, -- still not present in the source data
  distance_cumulative_m                                           AS distance,
  NULL::DOUBLE                                                    AS calories,      -- still not present in the source data
  -- worked out by the importer (db/nearest_land.py via dwp_publish.import_sql)
  nearest_land_lat,
  nearest_land_lon,
  avg_speed_1k  -- the importer's too (db/avg_speed_1k.py)
FROM read_csv_auto(getvariable('csv_path'));

-- Re-import support: match an existing run by overlapping time
-- range rather than an exact timestamp, and replace it in place
-- instead of creating a duplicate. An exact match on the earliest
-- trackpoint timestamp isn't reliable: GPX files that have been
-- laundered through another system can come back with timestamps
-- shifted by a few seconds. Since no two real runs ever start
-- within a few minutes of each other or overlap in time, any
-- existing run whose (buffered) time range overlaps the new run's
-- range must be the same run, so we match on that instead. Only the same
-- rider's runs, though: two riders on the same downwind overlap all the
-- time.
CREATE TEMP TABLE new_run_range AS
SELECT min(ts) AS start_ts, max(ts) AS end_ts FROM run_points;

CREATE TEMP TABLE existing_run AS
SELECT dwid
FROM dws
WHERE dwid IN (SELECT id FROM dwlist WHERE rider = getvariable('rider'))
GROUP BY dwid
HAVING min(ts) - INTERVAL '5 minutes' <= (SELECT end_ts FROM new_run_range)
   AND max(ts) + INTERVAL '5 minutes' >= (SELECT start_ts FROM new_run_range)
   -- DWP_KEEP_EXISTING (for a bulk importer that checks overlaps itself):
   -- never replace anything. Two real sessions minutes apart (a SUP, then
   -- another board) are within the 5-minute buffer of each other.
   AND coalesce(getenv('DWP_KEEP_EXISTING'), '') = ''
UNION
-- A run entered by hand (import-manual.sql) has no trackpoints, so match
-- it on its summary times instead, and the real track replaces it.
SELECT id
FROM dwlist l
WHERE l.rider = getvariable('rider')
  AND NOT EXISTS (SELECT 1 FROM dws WHERE dws.dwid = l.id)
  AND to_timestamp(l.ts) - INTERVAL '5 minutes' <= (SELECT end_ts FROM new_run_range)
  AND to_timestamp(l.ts + l.duration_sec) + INTERVAL '5 minutes' >= (SELECT start_ts FROM new_run_range)
  AND coalesce(getenv('DWP_KEEP_EXISTING'), '') = '';

SELECT 'replacing ' || count(*) || ' existing run(s): ' ||
       coalesce(string_agg(dwid::VARCHAR, ', '), '(none)') AS reimport_notice
FROM existing_run;

-- A re-import starts clean: the replaced run's trim, synthesized points
-- (synth_points in schema.sql), top-speed exclusions and gear links go with
-- it, and nothing carries over to the new run. The gear itself stays: the
-- rider may well take it out again.
DELETE FROM run_trims WHERE dwid IN (SELECT dwid FROM existing_run);
DELETE FROM synth_points WHERE dwid IN (SELECT dwid FROM existing_run);
DELETE FROM speed_exclusions WHERE dwid IN (SELECT dwid FROM existing_run);
DELETE FROM run_recorder WHERE dwid IN (SELECT dwid FROM existing_run);
DELETE FROM run_pins WHERE dwid IN (SELECT dwid FROM existing_run);
-- Except the rider's pin edits (dwp #192): their notes, moves, deletes and
-- added pins are carried to the new run below.
CREATE TEMP TABLE kept_pin_edits AS
SELECT * FROM pin_edits WHERE dwid IN (SELECT dwid FROM existing_run);
DELETE FROM pin_edits WHERE dwid IN (SELECT dwid FROM existing_run);
DELETE FROM run_gear WHERE dwid IN (SELECT dwid FROM existing_run);
DELETE FROM dws WHERE dwid IN (SELECT dwid FROM existing_run);
DELETE FROM dwlist WHERE id IN (SELECT dwid FROM existing_run);

DROP TABLE existing_run;
DROP TABLE new_run_range;

CREATE TEMP TABLE new_run AS
SELECT gen_random_uuid() AS dwid;

INSERT INTO dwlist (id, rider, activity, downwind)
SELECT
  dwid,
  getvariable('rider'),
  getvariable('activity'),
  getvariable('downwind')
FROM new_run;

CREATE TEMP TABLE run_points_avg AS
SELECT
  p.*,
  AVG(p.speed) OVER (
    ORDER BY p.ts
    RANGE BETWEEN INTERVAL '15' SECOND PRECEDING AND CURRENT ROW
  ) AS avg_speed_15s
FROM run_points p;

INSERT INTO dws (
  dwid, tsi, ts, date, time, lat, lon, speed, heading, hr,
  distance, calories, nearest_land_lat, nearest_land_lon,
  avg_speed_15s, avg_speed_1k
)
SELECT
  (SELECT dwid FROM new_run) AS dwid,
  p.tsi,
  p.ts,
  p.date, p.time,
  p.lat, p.lon,
  p.speed,
  p.heading,
  nullif(p.hr, 0),
  p.distance,
  p.calories,
  p.nearest_land_lat, p.nearest_land_lon,
  p.avg_speed_15s, p.avg_speed_1k
FROM run_points_avg AS p;

DROP TABLE run_points;
DROP TABLE run_points_avg;

-- What the app that recorded it saw (run_recorder in schema.sql):
-- import_sql makes recorder_rows from the GPX, empty for most.
INSERT INTO run_recorder (dwid, ts, kind, detail, until_ts, beats)
SELECT (SELECT dwid FROM new_run), ts::TIMESTAMPTZ, kind, detail, until_ts::TIMESTAMPTZ, beats
FROM recorder_rows;
DROP TABLE recorder_rows;

-- Pins the rider dropped (run_pins in schema.sql), from the GPX's waypoints.
INSERT INTO run_pins (dwid, ts, lat, lon, "name")
SELECT (SELECT dwid FROM new_run), ts::TIMESTAMPTZ, lat, lon, "name"
FROM pin_rows;
DROP TABLE pin_rows;
INSERT INTO pin_edits SELECT * REPLACE ((SELECT dwid FROM new_run) AS dwid) FROM kept_pin_edits;
DROP TABLE kept_pin_edits;

-- Stats from the trackpoints (run-stats.sql, which import_sql puts here).
CREATE TEMP TABLE restat AS SELECT dwid FROM new_run;
-- Trimmed first where it starts or ends on land (auto-trim.sql).
-- @auto-trim.sql
-- @run-stats.sql

-- No DWP_FOIL: the foil from the rider's latest run of the same activity
-- that started here (unless DWP_NO_FOIL says to leave it unset, or the
-- activity takes no foil). Their gear now (dwp #99), through run_gear.
SET VARIABLE run_foil = CASE
  WHEN coalesce(getenv('DWP_NO_FOIL'), '') <> '' OR NOT getvariable('takes_foil')
    OR coalesce(getenv('DWP_FOIL'), '') <> ''
    THEN getvariable('foil')
  ELSE coalesce(
         (SELECT g."name" FROM dwlist p
            JOIN run_gear rg ON rg.dwid = p.id
            JOIN gear g ON g.id = rg.gear_id
          WHERE g.kind = 'foil' AND g.rider = p.rider
            AND p.activity = getvariable('activity')
            AND p.start_pos = (SELECT start_pos FROM dwlist WHERE id = (SELECT dwid FROM new_run))
          ORDER BY p.ts DESC LIMIT 1),
         error(CASE WHEN (SELECT start_pos FROM dwlist WHERE id = (SELECT dwid FROM new_run)) IS NULL
                 THEN 'the run doesn''t start near a known beach, so there''s no foil to take from an earlier run there; set DWP_FOIL'
                 ELSE 'no earlier run from beach '
                      || (SELECT start_pos::VARCHAR FROM dwlist WHERE id = (SELECT dwid FROM new_run))
                      || ' to take a foil from; set DWP_FOIL' END))
  END;

-- The run's gear (dwp #99): one gear row per name it resolved to -- an
-- existing one wins, a new name is created -- and the run links to them.
INSERT OR IGNORE INTO gear (id, rider, kind, "name", retired)
SELECT gen_random_uuid(), getvariable('rider'), 'board', getvariable('board'), false
WHERE getvariable('board') IS NOT NULL;

INSERT OR IGNORE INTO gear (id, rider, kind, "name", retired)
SELECT gen_random_uuid(), getvariable('rider'), 'foil', getvariable('run_foil'), false
WHERE getvariable('run_foil') IS NOT NULL;

INSERT OR IGNORE INTO run_gear (dwid, gear_id)
SELECT (SELECT dwid FROM new_run), g.id
FROM gear g
WHERE g.rider = getvariable('rider')
  AND ((g.kind = 'board' AND g."name" = getvariable('board'))
    OR (g.kind = 'foil' AND g."name" = getvariable('run_foil')));

-- Gear of the activity's other kinds the app recorded (a wing, a kite:
-- dwp #100), from the GPX (import_sql's extra_gear, empty for most): the
-- rider's own row of that name, made if new, and the run's link to it.
INSERT OR IGNORE INTO gear (id, rider, kind, "name", retired)
SELECT gen_random_uuid(), getvariable('rider'), e.kind, e."name", false
FROM extra_gear e
WHERE e.kind IN (SELECT kind FROM activity_kinds WHERE activity = getvariable('activity'));

INSERT OR IGNORE INTO run_gear (dwid, gear_id)
SELECT (SELECT dwid FROM new_run), g.id
FROM gear g JOIN extra_gear e ON e.kind = g.kind AND e."name" = g."name"
WHERE g.rider = getvariable('rider')
  AND e.kind IN (SELECT kind FROM activity_kinds WHERE activity = getvariable('activity'));

DROP TABLE extra_gear;

SELECT g."name" AS foil
FROM run_gear rg JOIN gear g ON g.id = rg.gear_id
WHERE rg.dwid = (SELECT dwid FROM new_run) AND g.kind = 'foil';

DROP TABLE new_run;

commit;
