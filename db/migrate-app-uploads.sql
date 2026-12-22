-- One-off migration for dwp #123 (re-import app runs the database lost).
--
-- Run it once against the database (DWP_DB is the directory holding
-- quack-init.sql, e.g. ~/.config/duckq/dwp), BEFORE deploying the new bot
-- and dwp-api: the bot records each app upload it imports in app_uploads,
-- and on start re-imports kept uploads with no record there and no run.
-- Without the table the bot logs and skips both, so uploads imported in
-- the meantime have no record, and one whose run was replaced or deleted
-- since would come back once the table exists.
--
--   cd "$DWP_DB" && duckdb --init quack-init.sql < .../db/migrate-app-uploads.sql
--
-- Keep it in step with db/schema.sql. Re-running it is harmless.

use dwp;

CREATE TABLE IF NOT EXISTS app_uploads(
  upload VARCHAR PRIMARY KEY,  -- dwp-api's upload id (the app's UUID)
  rider VARCHAR,
  dwid UUID,
  imported_at TIMESTAMP WITH TIME ZONE
);
