-- dwp #238, #240: ocean current along the runs and each run's current
-- (db/current-ingest). Run once with duckq before deploying the code that
-- fills them; schema.sql has them too. Safe to run again (a database that
-- ran the first version, with only ocean_current, gets run_current).
CREATE TABLE IF NOT EXISTS ocean_current(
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

CREATE TABLE IF NOT EXISTS run_current(
  dwid UUID,
  label VARCHAR,
  along_kn DOUBLE,
  cross_kn DOUBLE,
  speed_kn DOUBLE,
  minutes INTEGER,
  final BOOLEAN,
  computed_at TIMESTAMP WITH TIME ZONE
);
