-- One-off migration for dwp #175 (every app and site edit kept in the
-- database, and in riders' exports).
--
-- Run it once against the database (DWP_DB is the directory holding
-- quack-init.sql, e.g. ~/.config/duckq/dwp):
--
--   cd "$DWP_DB" && duckdb --init quack-init.sql < .../db/migrate-app-edits.sql
--
-- run-events-sync copies dwp-api's edits into it; until it exists the sync
-- leaves edits out and says so, and exports leave them out.
--
-- Keep it in step with db/schema.sql. Re-running it is harmless.

use dwp;

CREATE TABLE IF NOT EXISTS app_edits(
  id UUID PRIMARY KEY,         -- made by the device when the rider asked
  device VARCHAR,              -- the device that sent it
  rider VARCHAR,
  run VARCHAR,                 -- the run's id (dwid); empty for a gear-item edit
  field VARCHAR,               -- activity, downwind, gear:<kind>, trim, glitch:<tsi>, split, join, gear-item:<kind>
  from_value VARCHAR,          -- JSON: what it was when asked; empty when the device couldn't know
  to_value VARCHAR,            -- JSON: what it's to be
  made TIMESTAMP WITH TIME ZONE,      -- when the rider asked (the device's clock)
  received TIMESTAMP WITH TIME ZONE,  -- when dwp-api took it
  state VARCHAR,               -- queued, applied, same, conflict, refused, failed
  current_value VARCHAR,       -- JSON: for a conflict, what the field was instead
  why VARCHAR,                 -- for refused or failed
  done TIMESTAMP WITH TIME ZONE,      -- when the bot settled it
  changed TIMESTAMP WITH TIME ZONE    -- the latest of received and done; the sync reads from its max
);
