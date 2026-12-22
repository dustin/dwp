-- One-off migration for dwp #138 (course times between beaches' start
-- and finish lines).
--
-- Run it once against the database (DWP_DB is the directory holding
-- quack-init.sql, e.g. ~/.config/duckq/dwp), BEFORE deploying the new
-- import, restat, bot and publish, whose run-stats.sql reads beach_lines
-- and writes dwlist.course_*:
--
--   cd "$DWP_DB" && duckdb --init quack-init.sql < .../db/migrate-courses.sql
--
-- It makes beach_lines, adds the course columns to dwlist and rebuilds
-- dwlist_resolved so its d.* has them. Re-running it is harmless.

use dwp;

begin;

CREATE TABLE IF NOT EXISTS beach_lines(
  beach UUID,
  kind VARCHAR,
  "name" VARCHAR,
  geom GEOMETRY
);

ALTER TABLE dwlist ADD COLUMN IF NOT EXISTS course_start timestamptz;
ALTER TABLE dwlist ADD COLUMN IF NOT EXISTS course_end timestamptz;
ALTER TABLE dwlist ADD COLUMN IF NOT EXISTS course_sec double;
ALTER TABLE dwlist ADD COLUMN IF NOT EXISTS course_distance double;

create or replace view dwlist_resolved as
select d.*, bs.name as start_beach, be.name as end_beach, bs.region as region,
       gb.name as board, gf.name as foil, gt.name as tail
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
left join (select rg.dwid, g."name" from run_gear rg join gear g on g.id = rg.gear_id
           where g.kind = 'tail'
           qualify row_number() over (partition by rg.dwid order by g.id) = 1) gt
       on gt.dwid = d.id
order by date, time;

commit;
