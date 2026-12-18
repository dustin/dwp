-- Enter a run by hand when there's no GPS track for it (the watch app failed
-- to capture or export it), from the workout summary.
--
-- Fill in the variables below and run it against the database (DWP_DB is the
-- directory holding quack-init.sql, e.g. ~/.config/duckq/dwp):
--
--   cd "$DWP_DB" && duckdb --init quack-init.sql < .../db/import-manual.sql
--
-- then ./publish to export and upload it.
--
-- What you get is a dwlist row with no trackpoints: the run shows up in the
-- run list, odometer, wind stats and buoy comparisons like any other. The
-- run page draws an approximate route (an arc out to sea between the start
-- and end beaches) and leaves the stats that need a track blank: time and
-- distance on foil, first paddle up, best 1k, longest segment, furthest from
-- land, min foiling HR.
--
-- If the real track turns up later, import it with import.sql as usual: it
-- replaces this row (matched by time). Re-running this script with the same
-- times replaces an earlier hand-entered row too, but it refuses to touch a
-- run that has a track.

use dwp;

begin;

SET VARIABLE rider = 'dustin';   -- whose run this is (dwlist.rider)
SELECT error('no rider ' || getvariable('rider') || ' in the riders table; add them first')
WHERE NOT EXISTS (SELECT 1 FROM riders WHERE rider = getvariable('rider'));

-- Max HR normally comes from the track, so dwlist has had nowhere to keep it.
ALTER TABLE dwlist ADD COLUMN IF NOT EXISTS max_hr DOUBLE;

SET VARIABLE tz = 'Pacific/Honolulu';

-- Give the offset (-10) so the times aren't read in the session's zone.
SET VARIABLE start_time = TIMESTAMPTZ '2026-10-04 15:54:11-10';
SET VARIABLE end_time   = TIMESTAMPTZ '2026-10-04 16:42:15-10';
SET VARIABLE distance_m = 14894.9995;
SET VARIABLE max_speed_ms = 9.975;   -- meters per second, as the watch reports it
SET VARIABLE avg_hr = 125;         -- whole-run average
SET VARIABLE max_hr = 172;
SET VARIABLE paddle_ups = 2;
-- Beach names as in the beaches table (and the run list), e.g. 'Maliko',
-- 'Kahului Harbor', 'Sugar Cove'.
SET VARIABLE start_beach = 'Green Church';
SET VARIABLE end_beach = 'Wailea';
-- The gear (dwp #99): names as in the gear table; a new name makes a gear
-- row. Null for none, set later with the bot's !gear / !foil / !board.
SET VARIABLE board = NULL;         -- e.g. 'Kalama Gator AP 7''8"'
SET VARIABLE foil = 'F4 Orca 685';
-- What was ridden and whether it was a downwinder (dwp #98): an
-- activities table slug; only downwinds count toward stats.
SET VARIABLE activity = 'sup_foil';
SET VARIABLE downwind = true;

-- Bail out on a beach name that doesn't match exactly one beach.
SELECT CASE
  WHEN (SELECT count(*) FROM beaches WHERE name = getvariable('start_beach')) <> 1
    THEN error('start_beach not found (or ambiguous): ' || getvariable('start_beach'))
  WHEN (SELECT count(*) FROM beaches WHERE name = getvariable('end_beach')) <> 1
    THEN error('end_beach not found (or ambiguous): ' || getvariable('end_beach'))
  WHEN getvariable('end_time') <= getvariable('start_time')
    THEN error('end_time must be after start_time')
  WHEN NOT EXISTS (SELECT 1 FROM activities WHERE slug = getvariable('activity'))
    THEN error('activity not found in the activities table: ' || getvariable('activity'))
END AS checks;

-- Never overwrite a run that has a real track. Only this rider's runs
-- count: someone else on the same downwind is a different run.
SELECT CASE WHEN EXISTS (
  SELECT 1
  FROM dws
  WHERE dwid IN (SELECT id FROM dwlist WHERE rider = getvariable('rider'))
  GROUP BY dwid
  HAVING min(ts) - INTERVAL '5 minutes' <= getvariable('end_time')
     AND max(ts) + INTERVAL '5 minutes' >= getvariable('start_time')
) THEN error('a run with a GPS track already covers this time') END AS no_tracked_overlap;

-- Replace an earlier hand-entered version of this run, gear links and all.
DELETE FROM run_gear
WHERE dwid IN (
  SELECT l.id FROM dwlist l
  WHERE l.rider = getvariable('rider')
    AND NOT EXISTS (SELECT 1 FROM dws WHERE dws.dwid = l.id)
    AND to_timestamp(l.ts) - INTERVAL '5 minutes' <= getvariable('end_time')
    AND to_timestamp(l.ts + l.duration_sec) + INTERVAL '5 minutes' >= getvariable('start_time'));

DELETE FROM dwlist l
WHERE l.rider = getvariable('rider')
  AND NOT EXISTS (SELECT 1 FROM dws WHERE dws.dwid = l.id)
  AND to_timestamp(l.ts) - INTERVAL '5 minutes' <= getvariable('end_time')
  AND to_timestamp(l.ts + l.duration_sec) + INTERVAL '5 minutes' >= getvariable('start_time');

CREATE TEMP TABLE new_run AS SELECT gen_random_uuid() AS dwid;

INSERT INTO dwlist (
  id, rider, ts, date, time, distance_km, duration_sec, avg_speed_kmh, max_speed_kmh,
  activity, downwind, description, start_pos, end_pos,
  paddle_up_count, avg_foiling_hr, max_hr
)
SELECT
  (SELECT dwid FROM new_run),
  getvariable('rider'),
  epoch(getvariable('start_time')),
  (getvariable('start_time') AT TIME ZONE getvariable('tz'))::DATE,
  (getvariable('start_time') AT TIME ZONE getvariable('tz'))::TIME,
  getvariable('distance_m') / 1000,
  epoch(getvariable('end_time')) - epoch(getvariable('start_time')),
  (getvariable('distance_m') / 1000)
    / ((epoch(getvariable('end_time')) - epoch(getvariable('start_time'))) / 3600),
  getvariable('max_speed_ms') * 3.6,
  getvariable('activity'),
  getvariable('downwind'),
  'Entered by hand, no GPS track.',
  (SELECT id FROM beaches WHERE name = getvariable('start_beach')),
  (SELECT id FROM beaches WHERE name = getvariable('end_beach')),
  getvariable('paddle_ups'),
  -- Normally the average while foiling; the whole-run average is the closest
  -- there is without a track (a little low, since it includes paddling).
  getvariable('avg_hr'),
  getvariable('max_hr');

-- The run's gear (dwp #99): one gear row per name -- an existing one wins,
-- a new name is created -- and the run links to them.
INSERT OR IGNORE INTO gear (id, rider, kind, "name", retired)
SELECT gen_random_uuid(), getvariable('rider'), 'board', getvariable('board'), false
WHERE getvariable('board') IS NOT NULL;

INSERT OR IGNORE INTO gear (id, rider, kind, "name", retired)
SELECT gen_random_uuid(), getvariable('rider'), 'foil', getvariable('foil'), false
WHERE getvariable('foil') IS NOT NULL;

INSERT OR IGNORE INTO run_gear (dwid, gear_id)
SELECT (SELECT dwid FROM new_run), g.id
FROM gear g
WHERE g.rider = getvariable('rider')
  AND ((g.kind = 'board' AND g."name" = getvariable('board'))
    OR (g.kind = 'foil' AND g."name" = getvariable('foil')));

DROP TABLE new_run;

SELECT date, time, round(distance_km, 2) AS km, duration_sec,
       round(avg_speed_kmh, 1) AS avg_kmh, round(max_speed_kmh, 1) AS max_kmh,
       paddle_up_count, start_beach, end_beach
FROM dwlist_resolved
WHERE ts = epoch(getvariable('start_time')) AND rider = getvariable('rider');

commit;
