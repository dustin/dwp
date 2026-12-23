-- One-off migration for dwp #160 (routes: #161, #162, #163).
--
-- Run it once against the database (DWP_DB is the directory holding
-- quack-init.sql, e.g. ~/.config/duckq/dwp), BEFORE deploying the publish
-- that writes runs/routes.json:
--
--   cd "$DWP_DB" && duckdb --init quack-init.sql < .../db/migrate-routes.sql
--
-- Re-running it is harmless.

use dwp;

begin;

CREATE TABLE IF NOT EXISTS routes(
  route VARCHAR, "name" VARCHAR,
  start_lat DOUBLE, start_lon DOUBLE, start_r DOUBLE,
  finish_lat DOUBLE, finish_lon DOUBLE, finish_r DOUBLE,
  finish_name VARCHAR, activities VARCHAR, warn_m DOUBLE, pickup_m DOUBLE,
  updated_at TIMESTAMPTZ
);
CREATE TABLE IF NOT EXISTS route_tracks(route VARCHAR, track VARCHAR, ts TIMESTAMPTZ, lat DOUBLE, lon DOUBLE);
CREATE TABLE IF NOT EXISTS route_track_ranks(route VARCHAR, track VARCHAR, "rank" INTEGER, activity VARCHAR);
CREATE TABLE IF NOT EXISTS route_edges(route VARCHAR, side VARCHAR, source VARCHAR, coords VARCHAR, made_at TIMESTAMPTZ);

commit;
