-- Riders' map emoji on their live sessions (live_sessions.emoji in schema.sql).
-- Run once on pitrick: duckq < db/migrate-live-emoji.sql
USE dwp;
ALTER TABLE live_sessions ADD COLUMN IF NOT EXISTS emoji VARCHAR;
