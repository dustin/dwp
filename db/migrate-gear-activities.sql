-- One-off migration for dwp #117 (what a piece of gear is for).
--
-- Run it once against the database (DWP_DB is the directory holding
-- quack-init.sql, e.g. ~/.config/duckq/dwp), BEFORE deploying the new
-- publish, bot and export, which read gear_activities:
--
--   cd "$DWP_DB" && duckdb --init quack-init.sql < .../db/migrate-gear-activities.sql
--
-- It creates the empty gear_activities table (db/schema.sql): every piece
-- of gear stays for every activity until the bot's !gearfor says otherwise.
-- Re-running it is harmless.

use dwp;

CREATE TABLE IF NOT EXISTS gear_activities(
  gear_id UUID,      -- gear.id
  activity VARCHAR,  -- activities.slug
  PRIMARY KEY (gear_id, activity)
);
