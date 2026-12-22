-- Auto trim (dwp #137): we ride in the water, so a run's trackpoints on
-- land at either end (rigging on the beach, the walk down Maliko gulch or
-- home again) don't count. Each run in the temp table restat(dwid), which
-- the caller makes, that has no trim yet gets one from its first to its
-- last trackpoint more than 25 m off land (dws.nearest_land_lat/lon is the
-- point itself on land; 25 m so a fix on the sand still counts as land,
-- as in strava/triage.py). A run with a trim already (the bot's !trim) is
-- left alone, so the auto trim never undoes one made by hand; !trim
-- changes this one like any other and !trim undo takes it away.
--
-- Only the ends: a point or a breakwater the rider walks over mid-run
-- stays in. Nothing happens to a run that never leaves land, that's
-- already off land at both ends, or that would keep under a minute.
--
-- import.sql pulls this in for a new run ahead of run-stats.sql
-- (dwp_publish.import_sql), and restat --auto-trim for old ones.

INSERT INTO run_trims (dwid, start_ts, end_ts, reason, added_at)
SELECT dwid,
       CASE WHEN w0 > t0 THEN w0 END,
       CASE WHEN w1 < t1 THEN w1 END,
       'auto: on land', now()
FROM (
  SELECT dwid, min(ts) AS t0, max(ts) AS t1,
         min(ts) FILTER (WHERE off_m > 25) AS w0,
         max(ts) FILTER (WHERE off_m > 25) AS w1
  FROM (
    -- Meters to the nearest land, flat-earth: plenty at 25 m.
    SELECT dwid, ts,
           111195.0 * sqrt(pow(lat - nearest_land_lat, 2)
                           + pow((lon - nearest_land_lon) * cos(radians(lat)), 2)) AS off_m
    FROM dws
    WHERE dwid IN (SELECT dwid FROM restat)
      AND NOT EXISTS (SELECT 1 FROM run_trims t WHERE t.dwid = dws.dwid)
      AND lat IS NOT NULL AND nearest_land_lat IS NOT NULL
  )
  GROUP BY dwid
)
WHERE w0 IS NOT NULL
  AND (w0 > t0 OR w1 < t1)
  AND epoch(w1) - epoch(w0) >= 60;
