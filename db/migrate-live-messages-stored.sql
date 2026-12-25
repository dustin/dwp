-- live_messages.stored (review 2026-12-25): when dwp-api wrote the
-- message, which db/run-events-sync now pages by instead of received.
-- Rows already here take their received, as dwp-api's own older rows do.
-- Run once, before the new run-events-sync:
--   cd "$DWP_DB" && duckdb --init quack-init.sql < db/migrate-live-messages-stored.sql
use dwp;
alter table live_messages add column if not exists stored DOUBLE;
update live_messages set stored = received where stored is null;
