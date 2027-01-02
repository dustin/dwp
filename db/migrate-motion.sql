-- Run once with duckq before deploying the code that uses it; schema.sql
-- has it too. Safe to run again.
-- dwp #265: watch motion captures (dwp #235), from dwp-api's staging by
-- db/motion-sync. A capture is one run's raw motion from the watch, 200 Hz
-- device motion in the watch's own axes (apps/apple/DwpFeed/Sources/
-- DwpFeed/MotionLog.swift): user acceleration and gravity in g, rotation
-- rate in rad/s. upload is the run's app upload id (app_upload_log.id).
CREATE TABLE IF NOT EXISTS motion_captures(
  upload VARCHAR PRIMARY KEY,
  rider VARCHAR,
  device VARCHAR,          -- the device that sent it (the phone, for a watch run)
  bytes BIGINT,            -- the gzipped CSV's size
  samples BIGINT,
  first_ts TIMESTAMPTZ,
  last_ts TIMESTAMPTZ,
  offered TIMESTAMPTZ,     -- dwp-api's clock
  complete TIMESTAMPTZ,
  loaded TIMESTAMPTZ       -- when motion-sync took it
);
CREATE TABLE IF NOT EXISTS motion_samples(
  upload VARCHAR,
  t_ms BIGINT,             -- epoch milliseconds
  ax FLOAT, ay FLOAT, az FLOAT,   -- user acceleration (g), gravity taken out
  gx FLOAT, gy FLOAT, gz FLOAT,   -- gravity (g): which way the watch faces
  rx FLOAT, ry FLOAT, rz FLOAT    -- rotation rate (rad/s)
);
