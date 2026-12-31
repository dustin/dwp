-- dwp #116, #139: which runs each crew membership (and each device's own two
-- crews) hears about, and each live run's activity. Run once with duckq
-- before deploying the run-events-sync that sends them; schema.sql has them
-- too. Safe to run again.
ALTER TABLE crew_members ADD COLUMN IF NOT EXISTS runs VARCHAR;
ALTER TABLE crew_members ADD COLUMN IF NOT EXISTS activities VARCHAR[];
ALTER TABLE push_devices ADD COLUMN IF NOT EXISTS runs VARCHAR;
ALTER TABLE push_devices ADD COLUMN IF NOT EXISTS activities VARCHAR[];
ALTER TABLE push_devices ADD COLUMN IF NOT EXISTS unregistered_runs VARCHAR;
ALTER TABLE push_devices ADD COLUMN IF NOT EXISTS unregistered_activities VARCHAR[];
ALTER TABLE live_sessions ADD COLUMN IF NOT EXISTS activity VARCHAR;
-- dwp #139: the conditions alerts each device wants
ALTER TABLE push_devices ADD COLUMN IF NOT EXISTS conditions_kihei INTEGER;
ALTER TABLE push_devices ADD COLUMN IF NOT EXISTS conditions_ns INTEGER;
