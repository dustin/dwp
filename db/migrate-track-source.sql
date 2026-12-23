-- One-off migration for dwp #149 (a run recorded on a watch and a phone
-- at once is merged into one at import): riders.track_source says whose
-- positions win. Walter likes his phone's; everyone else gets the watch's.
--
-- Run it once against the database (DWP_DB is the directory holding
-- quack-init.sql, e.g. ~/.config/duckq/dwp), before deploying the new bot:
-- the bot reads the column when it merges, and an import that needs it
-- fails (and is tried again later) until it's there.
--
--   cd "$DWP_DB" && duckdb --init quack-init.sql < .../db/migrate-track-source.sql
--
-- Keep it in step with db/schema.sql. Re-running it is harmless.

use dwp;

ALTER TABLE riders ADD COLUMN IF NOT EXISTS track_source VARCHAR;
UPDATE riders SET track_source = 'phone' WHERE rider = 'walter' AND track_source IS NULL;
