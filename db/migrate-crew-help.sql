-- Need help became a crew notification flag (dwp b45bbf3, 2026-12-25).
-- Run once on pitrick before switching to the new sync: duckq < db/migrate-crew-help.sql
-- The values are dwp-api's (its SQLite migrates itself); the next sync replaces these.
ALTER TABLE crew_members ADD COLUMN IF NOT EXISTS help VARCHAR;  -- ignore | notify
UPDATE crew_members SET help = 'notify' WHERE help IS NULL;
ALTER TABLE push_devices ADD COLUMN IF NOT EXISTS unregistered_help BOOLEAN;  -- null: as help (an older app)
