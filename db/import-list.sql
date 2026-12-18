-- Update the list from a Waterspeed export (Dustin's runs only)

use dwp;

begin;

-- Every Waterspeed run is a SUP foil downwind (dwp #98); edit here if one
-- ever isn't.
SET VARIABLE activity = 'sup_foil';
SET VARIABLE downwind = true;

merge into dwlist as l
  using (
    select
    strftime(make_timestamptz((d."Timestamp (from 1970)" * 1000000)::bigint), 'Waterspeed %Y-%m-%d %H.%M.%S') as filename,
    d."Timestamp (from 1970)" as ts, d.Date as date, d.Time as time,
    d."Max Speed (kmh)" as max_speed_kmh, d."Avg Speed (kmh)" as avg_speed_kmh,
    d.Name as name, D.Desc as description, d.Feeling as feeling,
    d."Duration (sec)" as duration_sec, d."Distance (km)" as distance_km,
    d."Equip 1" as board, d."Equip 2" as foil
    from "~/Downloads/list.csv" as d
  ) as ups
  on (l.filename = ups.filename)
  when matched then update
    set ts = ups.ts,
        date = ups.date, time = ups.time,
        max_speed_kmh = ups.max_speed_kmh, avg_speed_kmh = ups.avg_speed_kmh,
        duration_sec = ups.duration_sec, distance_km = ups.distance_km,
        feeling = ups.feeling, board = ups.board, foil = ups.foil
  when not matched then insert (
    id, rider, filename, activity, downwind, ts, date, time,
      max_speed_kmh, avg_speed_kmh, duration_sec, distance_km,
      feeling, board, foil
  ) VALUES ( uuidv7(), 'dustin', ups.filename, getvariable('activity'),
      getvariable('downwind'), ups.ts, ups.date, ups.time,
      ups.max_speed_kmh, ups.avg_speed_kmh, ups.duration_sec, ups.distance_km,
      ups.feeling, ups.board, ups.foil
  );

  commit;
