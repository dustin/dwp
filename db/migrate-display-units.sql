-- dwp #255: the units each person reads numbers in, from dwp-api's
-- display_units (db/run-events-sync). Run once with duckq before deploying
-- the code that uses it; schema.sql has it too. Safe to run again.
CREATE TABLE IF NOT EXISTS app_display_units(
  kind VARCHAR,
  owner VARCHAR,
  units JSON,              -- {wind, speed, distance, temperature, height, clock, date}
  changed TIMESTAMPTZ,
  PRIMARY KEY (kind, owner)
);
