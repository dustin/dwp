-- Update the list from a Waterspeed export (Dustin's runs only)

use dwp;

begin;

-- Every Waterspeed run is a SUP foil downwind (dwp #98); edit here if one
-- ever isn't.
SET VARIABLE activity = 'sup_foil';
SET VARIABLE downwind = true;

-- The export's own gear names (dwp #99): "Equip 1" is the board, "Equip 2"
-- the foil, by filename. An empty one is none.
CREATE TEMP TABLE ups_gear AS
SELECT
  strftime(make_timestamptz((d."Timestamp (from 1970)" * 1000000)::bigint), 'Waterspeed %Y-%m-%d %H.%M.%S') as filename,
  nullif(d."Equip 1", '') as board,
  nullif(d."Equip 2", '') as foil
from "~/Downloads/list.csv" as d;

merge into dwlist as l
  using (
    select
    strftime(make_timestamptz((d."Timestamp (from 1970)" * 1000000)::bigint), 'Waterspeed %Y-%m-%d %H.%M.%S') as filename,
    d."Timestamp (from 1970)" as ts, d.Date as date, d.Time as time,
    d."Max Speed (kmh)" as max_speed_kmh, d."Avg Speed (kmh)" as avg_speed_kmh,
    d.Name as name, D.Desc as description, d.Feeling as feeling,
    d."Duration (sec)" as duration_sec, d."Distance (km)" as distance_km
    from "~/Downloads/list.csv" as d
  ) as ups
  on (l.filename = ups.filename)
  when matched then update
    set ts = ups.ts,
        date = ups.date, time = ups.time,
        max_speed_kmh = ups.max_speed_kmh, avg_speed_kmh = ups.avg_speed_kmh,
        duration_sec = ups.duration_sec, distance_km = ups.distance_km,
        feeling = ups.feeling
  when not matched then insert (
    id, rider, filename, activity, downwind, ts, date, time,
      max_speed_kmh, avg_speed_kmh, duration_sec, distance_km,
      feeling
  ) VALUES ( uuidv7(), 'dustin', ups.filename, getvariable('activity'),
      getvariable('downwind'), ups.ts, ups.date, ups.time,
      ups.max_speed_kmh, ups.avg_speed_kmh, ups.duration_sec, ups.distance_km,
      ups.feeling
  );

-- One gear row per distinct name in the export, and every run in it linked
-- to the board and foil it names (the links are replaced, so an edited
-- name takes effect).
INSERT OR IGNORE INTO gear (id, rider, kind, "name", retired)
SELECT gen_random_uuid(), 'dustin', 'board', board, false
FROM (SELECT DISTINCT board FROM ups_gear WHERE board IS NOT NULL);

INSERT OR IGNORE INTO gear (id, rider, kind, "name", retired)
SELECT gen_random_uuid(), 'dustin', 'foil', foil, false
FROM (SELECT DISTINCT foil FROM ups_gear WHERE foil IS NOT NULL);

DELETE FROM run_gear
WHERE dwid IN (SELECT l.id FROM dwlist l JOIN ups_gear u ON u.filename = l.filename);

INSERT OR IGNORE INTO run_gear (dwid, gear_id)
SELECT l.id, g.id
FROM dwlist l
JOIN ups_gear u ON u.filename = l.filename
JOIN gear g ON g.rider = 'dustin'
  AND ((g.kind = 'board' AND g."name" = u.board)
    OR (g.kind = 'foil' AND g."name" = u.foil));

DROP TABLE ups_gear;

  commit;
