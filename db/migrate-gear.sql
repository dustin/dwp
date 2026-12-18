-- One-off migration for dwp #99 (gear, run_gear replace dwlist.board/foil).
--
-- Run it once against the database (DWP_DB is the directory holding
-- quack-init.sql, e.g. ~/.config/duckq/dwp), AFTER db/migrate-activity.sql
-- and BEFORE deploying the new publish and bot, which read a run's gear
-- through dwlist_resolved:
--
--   cd "$DWP_DB" && duckdb --init quack-init.sql < .../db/migrate-gear.sql
--
-- It creates the gear and run_gear tables, makes one gear row per distinct
-- board and foil a rider has used (apphia's "F1 Momentum 716" normalized to
-- the F-One Momentum 716 it is), links every run to the gear it names, drops
-- dwlist.board and dwlist.foil, and rebuilds dwlist_resolved so board and
-- foil keep their column names -- runs.csv and every reader of the view are
-- unchanged.
--
-- Re-running it is harmless: the gear and the links are INSERT OR IGNORE
-- against the (rider, kind, name) unique key, and the column drops are IF
-- EXISTS. The one error a second run reports -- the seed SELECTs below
-- finding no board column to read -- is expected, and it stands apart from
-- the rest so it cannot roll the seeds back with it.

use dwp;

begin;

CREATE TABLE IF NOT EXISTS gear(
  id UUID PRIMARY KEY,
  rider VARCHAR,   -- riders.rider: whose gear this is
  kind VARCHAR,    -- gear_kinds.kind: board, foil, wing, ...
  "name" VARCHAR,  -- as the rider names it, e.g. 'F4 Orca 685'
  retired BOOLEAN, -- true: not riding it any more; runs still link to it
  UNIQUE (rider, kind, "name")
);

CREATE TABLE IF NOT EXISTS run_gear(
  dwid UUID,    -- dwlist.id
  gear_id UUID, -- gear.id
  PRIMARY KEY (dwid, gear_id)
);

-- One gear row per distinct board and foil a rider has used.
INSERT OR IGNORE INTO gear (id, rider, kind, "name", retired)
SELECT gen_random_uuid(), rider, 'board', board, false
FROM (SELECT DISTINCT rider, board FROM dwlist WHERE board IS NOT NULL);

INSERT OR IGNORE INTO gear (id, rider, kind, "name", retired)
SELECT gen_random_uuid(), rider, 'foil',
       CASE WHEN foil = 'F1 Momentum 716' THEN 'F-One Momentum 716' ELSE foil END,
       false
FROM (SELECT DISTINCT rider, foil FROM dwlist WHERE foil IS NOT NULL);

-- Every run linked to the gear it names: its board and its foil, if any.
INSERT OR IGNORE INTO run_gear (dwid, gear_id)
SELECT l.id, g.id
FROM dwlist l
JOIN gear g ON g.rider = l.rider AND g.kind = 'board' AND g."name" = l.board
WHERE l.board IS NOT NULL;

INSERT OR IGNORE INTO run_gear (dwid, gear_id)
SELECT l.id, g.id
FROM dwlist l
JOIN gear g ON g.rider = l.rider AND g.kind = 'foil'
  AND g."name" = CASE WHEN l.foil = 'F1 Momentum 716' THEN 'F-One Momentum 716' ELSE l.foil END
WHERE l.foil IS NOT NULL;

commit;

-- The column drops and the view stand apart from the seeds above: on a
-- database that is already migrated (the columns are gone), the seed SELECTs
-- error and that error alone -- DuckDB would roll the whole transaction back
-- with it, gear rows and links included.

ALTER TABLE dwlist DROP COLUMN IF EXISTS board;
ALTER TABLE dwlist DROP COLUMN IF EXISTS foil;

begin;

-- board and foil keep their column names through the joins (dwp #99): the
-- name of the run's board and of its foil, null for a run that took
-- neither. Each join is one row per run at most: run_gear holds every
-- kind's link, so the kind filter goes in the join itself, not after it
-- (joining run_gear twice would cross-product a run's board and foil
-- links into four rows).
create or replace view dwlist_resolved as
select d.*, bs.name as start_beach, be.name as end_beach, bs.region as region,
       gb.name as board, gf.name as foil
from dwlist d
left join beaches bs on bs.id = start_pos
left join beaches be on be.id = end_pos
left join (select rg.dwid, g."name" from run_gear rg join gear g on g.id = rg.gear_id
           where g.kind = 'board'
           qualify row_number() over (partition by rg.dwid order by g.id) = 1) gb
       on gb.dwid = d.id
left join (select rg.dwid, g."name" from run_gear rg join gear g on g.id = rg.gear_id
           where g.kind = 'foil'
           qualify row_number() over (partition by rg.dwid order by g.id) = 1) gf
       on gf.dwid = d.id
order by date, time;

commit;