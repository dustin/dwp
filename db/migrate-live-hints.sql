-- live_hints, live_hint_receipts (dwp #209, Dustin 2026-12-25: "Yes, let's
-- keep escort messages"): an escort's hints and who got or acknowledged
-- them, copied from dwp-api by run-events-sync. Run once, before the sync
-- that copies them (it leaves them out until they exist).
use dwp;
create table if not exists live_hints(
  session VARCHAR,
  id VARCHAR,
  t DOUBLE,
  kind VARCHAR,
  text VARCHAR,
  to_riders JSON,
  lat DOUBLE,
  lon DOUBLE,
  extra JSON,
  received DOUBLE,
  stored DOUBLE,
  PRIMARY KEY (session, id)
);
create table if not exists live_hint_receipts(
  session VARCHAR,
  hint VARCHAR,
  state VARCHAR,
  said_at DOUBLE,
  stored DOUBLE,
  PRIMARY KEY (session, hint, state)
);
