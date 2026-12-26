-- dwp #192: pin edits (notes, moves, deletes, added pins, icons). Run once
-- with duckq before deploying the code that reads them; schema.sql has
-- both. Safe to run again: a database that ran an earlier version (no
-- icon, description or on_track) gets the columns and the view's.
USE dwp;
-- The rider's changes to their pins (dwp #192): a note, a move along the
-- track, a delete, and pins they added afterwards. One row per pin, its
-- state now (the edit log, app_edits, has each change). pin is a recorded
-- pin's id, the epoch milliseconds of its run_pins.ts, or an added pin's
-- id (a UUID its device made). at is the recorded pin's time, null for an
-- added pin. ts is when along the track it is now and lat/lon where:
-- for a moved recorded pin the trackpoint nearest ts, for an added pin
-- wherever the rider put it; null ts/lat/lon = as recorded. Kept through
-- a re-import (carried to the new run) and a split or join (following
-- coalesce(at, ts)), deleted with the run.
CREATE TABLE IF NOT EXISTS pin_edits(
  dwid UUID,
  pin VARCHAR,
  "at" TIMESTAMP WITH TIME ZONE,
  ts TIMESTAMP WITH TIME ZONE,
  lat DOUBLE,
  lon DOUBLE,
  note VARCHAR,
  deleted BOOLEAN,
  edited_at TIMESTAMP WITH TIME ZONE,
  edited_by VARCHAR,
  -- The pin's icon (one emoji), null for 📍 (the coordinator offered
  -- this 2026-12-26, Dustin 👍).
  icon VARCHAR,
  -- More about it than its title (note): what a map app shows on a tap
  -- (Dustin chose title + description, 2026-12-26).
  description VARCHAR,
  -- An added pin that sits on the track (Dustin 2026-12-26: be explicit):
  -- its lat/lon is the trackpoint nearest ts, kept there as a recorded
  -- pin's is; false or null = wherever the rider put it, time set apart.
  -- Recorded pins are always on the track.
  on_track BOOLEAN
);
ALTER TABLE pin_edits ADD COLUMN IF NOT EXISTS icon VARCHAR;
ALTER TABLE pin_edits ADD COLUMN IF NOT EXISTS description VARCHAR;
ALTER TABLE pin_edits ADD COLUMN IF NOT EXISTS on_track BOOLEAN;

-- A run's pins as the rider wants them shown (dwp #192): the recorded ones
-- with their edits, less those deleted, and the ones they added.
CREATE OR REPLACE VIEW run_pins_shown AS
SELECT p.dwid, epoch_ms(p.ts)::VARCHAR AS pin, coalesce(e.ts, p.ts) AS ts,
       coalesce(e.lat, p.lat) AS lat, coalesce(e.lon, p.lon) AS lon, p."name", e.note,
       coalesce(e.ts <> p.ts, false) AS moved, false AS added, e.icon, e.description, true AS on_track
FROM run_pins p
LEFT JOIN pin_edits e ON e.dwid = p.dwid AND e.pin = epoch_ms(p.ts)::VARCHAR
WHERE NOT coalesce(e.deleted, false)
UNION ALL
SELECT e.dwid, e.pin, e.ts, e.lat, e.lon, NULL::VARCHAR AS "name", e.note, false AS moved, true AS added, e.icon, e.description,
       coalesce(e.on_track, false) AS on_track
FROM pin_edits e
WHERE e."at" IS NULL AND NOT coalesce(e.deleted, false);
