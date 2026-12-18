-- One-off migration for dwp #98 (activities table, downwind flag).
--
-- Run it once against the database (DWP_DB is the directory holding
-- quack-init.sql, e.g. ~/.config/duckq/dwp), BEFORE deploying the new
-- publish and bot, which read dwlist.activity and dwlist.downwind:
--
--   cd "$DWP_DB" && duckdb --init quack-init.sql < .../db/migrate-activity.sql
--
-- It creates the activities, gear_kinds and activity_kinds tables with
-- their seed rows, renames dwlist.sport to dwlist.activity, adds
-- dwlist.downwind, and declares every existing run a SUP foil downwind
-- (they all are: sport was the literal 'Downwind' and nothing else has
-- been recorded yet).
--
-- Re-running it is harmless: the seeds are INSERT OR IGNORE, and the
-- RENAME below errors on a database that is already migrated (or was
-- created from the current schema.sql, which has activity and downwind
-- already) -- that one error is expected, and it stands apart from the
-- transactions so it cannot roll the seeds back with it.

use dwp;

begin;

CREATE TABLE IF NOT EXISTS activities(
  slug VARCHAR PRIMARY KEY, -- e.g. 'sup_foil'; what dwlist.activity holds
  "name" VARCHAR, -- as the site shows it, e.g. 'SUP foil'
  health VARCHAR -- the Health workout word run_health.activity uses
);

CREATE TABLE IF NOT EXISTS gear_kinds(
  kind VARCHAR PRIMARY KEY, -- e.g. 'board', 'foil', 'wing'
  "name" VARCHAR
);

CREATE TABLE IF NOT EXISTS activity_kinds(
  activity VARCHAR, -- activities.slug
  kind VARCHAR,     -- gear_kinds.kind
  PRIMARY KEY (activity, kind)
);

-- The same seed rows as db/schema.sql: keep the two in step.
INSERT OR IGNORE INTO gear_kinds (kind, "name") VALUES
  ('board', 'Board'),
  ('foil', 'Foil'),
  ('wing', 'Wing'),
  ('parawing', 'Parawing'),
  ('kite', 'Kite');

INSERT OR IGNORE INTO activities (slug, "name", health) VALUES
  ('sup_foil', 'SUP foil', 'paddle'),
  ('prone', 'Prone paddle', 'paddle'),
  ('wing', 'Wing', 'sail'),
  ('parawing', 'Parawing', 'sail'),
  ('kite', 'Kite', 'water'),
  ('foildrive', 'Foil drive', 'paddle'),
  ('sup', 'SUP', 'paddle');

INSERT OR IGNORE INTO activity_kinds (activity, kind) VALUES
  ('sup_foil', 'board'),
  ('sup_foil', 'foil'),
  ('prone', 'board'),
  ('prone', 'foil'),
  ('wing', 'board'),
  ('wing', 'foil'),
  ('wing', 'wing'),
  ('parawing', 'board'),
  ('parawing', 'foil'),
  ('parawing', 'parawing'),
  ('kite', 'board'),
  ('kite', 'foil'),
  ('kite', 'kite'),
  ('foildrive', 'board'),
  ('foildrive', 'foil'),
  ('sup', 'board');

-- Wing and parawing were 'paddle' in the first version of this file;
-- Apple Watch riders usually record winging as sailing.
UPDATE activities SET health = 'sail'
  WHERE slug IN ('wing', 'parawing') AND health = 'paddle';

commit;

-- The rename and the backfill stand apart from the seeds above: on a
-- database that is already migrated (or was created from the current
-- schema.sql), the RENAME errors and that error alone -- DuckDB would
-- roll the whole transaction back with it, seeds and all.
ALTER TABLE dwlist RENAME COLUMN sport TO activity;
ALTER TABLE dwlist ADD COLUMN IF NOT EXISTS downwind BOOLEAN;

begin;

-- Every run so far is a SUP foil downwind.
UPDATE dwlist SET activity = 'sup_foil'
  WHERE activity IS NULL OR activity = 'Downwind';
UPDATE dwlist SET downwind = true WHERE downwind IS NULL;

commit;