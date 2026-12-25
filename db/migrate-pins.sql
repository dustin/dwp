-- Pins from the watch's Action button (run_pins in schema.sql).
-- Run once on pitrick: duckq < db/migrate-pins.sql
USE dwp;
CREATE TABLE IF NOT EXISTS run_pins(
  dwid UUID,
  ts TIMESTAMP WITH TIME ZONE,
  lat DOUBLE,
  lon DOUBLE,
  "name" VARCHAR
);
