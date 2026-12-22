-- One-off migration for dwp #123 (re-import room runs the database lost).
--
-- Run it once against the database (DWP_DB is the directory holding
-- quack-init.sql, e.g. ~/.config/duckq/dwp):
--
--   cd "$DWP_DB" && duckdb --init quack-init.sql < .../db/migrate-matrix-imports.sql
--
-- The bot records each room GPX it imports in matrix_imports, and on start
-- imports again archived room files with no record and no run. Without the
-- table it logs and skips both. Files archived before the table's first
-- record are only recorded, never imported again (bot/originals.py lost),
-- so running this late brings back nothing you deleted, split or replaced.
--
-- Keep it in step with db/schema.sql. Re-running it is harmless.

use dwp;

CREATE TABLE IF NOT EXISTS matrix_imports(
  sha256 VARCHAR PRIMARY KEY,  -- the file's, hex
  rider VARCHAR,
  dwid UUID,
  imported_at TIMESTAMP WITH TIME ZONE
);
