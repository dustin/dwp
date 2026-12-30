-- One-off (2026-12-30): Marie's 2026-12-13 run (38c6910e) has no recording
-- of its own: Venturi saved no route, so db/synth-marie-2026-12-13 (removed
-- in fe77059) imported Dustin's track of the same ride as hers, with
-- speed_exclusions on every point. That left it holding his top speed,
-- foiling speed and distance from land as her records. Its points move to
-- synth_points (a route that says nothing about speed, heart rate or
-- foiling; runs.csv borrowed_route), and the exclusions go.
--
--   duckq < db/fix-marie-2026-12-13-borrowed.sql
--   db/restat 38c6910e-9d73-4d32-8764-cd8980f13316
--
-- dwp #248. Run it after pitrick has the dwp that knows such runs (export-lists.sql
-- has_track, dwp_publish's Tracks). Running it twice does nothing more.
use dwp;
begin;
insert into synth_points (dwid, tsi, ts, date, "time", lat, lon, distance, source, added_at)
select dwid, tsi, ts, date, "time", lat, lon, distance,
       'Dustin''s track from the same ride (Marie''s Venturi session saved no route)', now()
from dws
where dwid = '38c6910e-9d73-4d32-8764-cd8980f13316'
  and not exists (select 1 from synth_points where dwid = '38c6910e-9d73-4d32-8764-cd8980f13316');
delete from speed_exclusions where dwid = '38c6910e-9d73-4d32-8764-cd8980f13316';
delete from dws where dwid = '38c6910e-9d73-4d32-8764-cd8980f13316';
commit;
select count(*) as synth_points from synth_points where dwid = '38c6910e-9d73-4d32-8764-cd8980f13316';
