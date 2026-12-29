-- dwp #238: ocean current along the runs (db/current-ingest). Run once with
-- duckq before deploying the code that fills it; schema.sql has it too.
-- Safe to run again.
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
