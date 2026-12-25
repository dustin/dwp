-- live_sessions.stopped (dwp #199): when an admin ended the session (the
-- bot's !end or !ban), so dwp-api keeps refusing it after a restart.
-- Older rows have none. Run once, before the new run-events-sync:
--   duckq < db/migrate-live-sessions-stopped.sql
use dwp;
alter table live_sessions add column if not exists stopped DOUBLE;
