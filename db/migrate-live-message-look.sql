-- One-off (unified messages, 2026-12-29): a rider's live message keeps its
-- look (emoji, color), as an escort's hint does. Run once with duckq on
-- pitrick after switching it to the run-events-sync that copies the column;
-- until then the sync fails and publish refuses (schema_check).
--
--     duckq -c 'ALTER TABLE live_messages ADD COLUMN extra JSON'
USE dwp;
ALTER TABLE live_messages ADD COLUMN extra JSON;
