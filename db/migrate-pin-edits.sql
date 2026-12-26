-- dwp #192: pin edits (notes, moves, deletes, added pins). Run once with
-- duckq before deploying the code that reads them; schema.sql has both.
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
CREATE TABLE pin_edits(
  dwid UUID,
  pin VARCHAR,
  "at" TIMESTAMP WITH TIME ZONE,
  ts TIMESTAMP WITH TIME ZONE,
  lat DOUBLE,
  lon DOUBLE,
  note VARCHAR,
  deleted BOOLEAN,
  edited_at TIMESTAMP WITH TIME ZONE,
  edited_by VARCHAR
);

-- A run's pins as the rider wants them shown (dwp #192): the recorded ones
-- with their edits, less those deleted, and the ones they added.
CREATE VIEW run_pins_shown AS
SELECT p.dwid, epoch_ms(p.ts)::VARCHAR AS pin, coalesce(e.ts, p.ts) AS ts,
       coalesce(e.lat, p.lat) AS lat, coalesce(e.lon, p.lon) AS lon, p."name", e.note,
       coalesce(e.ts <> p.ts, false) AS moved, false AS added
FROM run_pins p
LEFT JOIN pin_edits e ON e.dwid = p.dwid AND e.pin = epoch_ms(p.ts)::VARCHAR
WHERE NOT coalesce(e.deleted, false)
UNION ALL
SELECT e.dwid, e.pin, e.ts, e.lat, e.lon, NULL::VARCHAR AS "name", e.note, false AS moved, true AS added
FROM pin_edits e
WHERE e."at" IS NULL AND NOT coalesce(e.deleted, false);
