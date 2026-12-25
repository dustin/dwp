-- dwp #195, once: the phones' own run stats and how they differ from the
-- database's (as in schema.sql).
--     duckq < db/migrate-run-checks.sql
-- What the phones computed of their runs before the server had them (dwp
-- #195, dwp-api's run_checks): LocalRun's stats from the upload's GPX with
-- runs/run-rules.json version `rules`, keyed as runs.json (times epoch
-- seconds, start_pos/end_pos beach ids). run_check_diffs sets them beside
-- the run the upload became.
CREATE TABLE IF NOT EXISTS app_run_checks(
  id BIGINT PRIMARY KEY,   -- dwp-api's; the sync pages by it
  upload VARCHAR,          -- app_uploads.upload
  rider VARCHAR,
  device VARCHAR,
  rules INTEGER,           -- run-rules.json's version
  app VARCHAR,             -- the build
  stats JSON,
  received DOUBLE          -- when dwp-api stored it
);
-- Every stat a phone sent that isn't what the database has for the run
-- (numbers within the corpus's tolerance, 1e-6 + 1e-9 relative, are the
-- same). edited: the run was trimmed by hand or had readings dropped since,
-- which the phone didn't know of, so a difference there may be explained.
CREATE OR REPLACE VIEW run_check_diffs AS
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

