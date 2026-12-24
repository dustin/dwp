-- dwp #176's corpus: 410 of Dustin's runs from Waterspeed, brought in by an
-- older importer (UUIDv7 ids; runs 2024-07-01 to 2026-08-01), have every dws point's ts 10 hours after its tsi:
-- it read UTC times as Hawaii time. tsi (what publish and the apps use)
-- is right. Their auto trims, speed exclusions and synthesized points were
-- made from the late ts, so they move with it. A trim end already in real
-- time (one made later, from the published track) is left alone: a run is
-- never 10 hours long, so the two ranges can't overlap. Run once, then
-- ./restat those runs (the query at the end lists them).
--     duckq < db/migrate-dws-ts.sql
BEGIN TRANSACTION;

CREATE OR REPLACE TEMP VIEW late AS
SELECT dwid, min(ts) AS lo, max(ts) AS hi
FROM dws GROUP BY dwid
HAVING abs(avg(epoch(ts) - tsi) - 36000) < 1;

UPDATE speed_exclusions AS e SET ts = e.ts - INTERVAL 10 HOUR
FROM late
WHERE e.dwid = late.dwid AND e.ts BETWEEN late.lo AND late.hi;

UPDATE run_trims AS t SET start_ts = t.start_ts - INTERVAL 10 HOUR
FROM late
WHERE t.dwid = late.dwid AND t.start_ts BETWEEN late.lo AND late.hi;

UPDATE run_trims AS t SET end_ts = t.end_ts - INTERVAL 10 HOUR
FROM late
WHERE t.dwid = late.dwid AND t.end_ts BETWEEN late.lo AND late.hi;

UPDATE synth_points SET ts = ts - INTERVAL 10 HOUR
WHERE abs(epoch(ts) - tsi - 36000) < 1;

CREATE OR REPLACE TEMP TABLE late_ids AS SELECT dwid FROM late;

UPDATE dws SET ts = ts - INTERVAL 10 HOUR
WHERE dwid IN (SELECT dwid FROM late_ids);

COMMIT;

-- the runs to restat
SELECT string_agg(dwid::varchar, ' ') AS restat FROM late_ids;
