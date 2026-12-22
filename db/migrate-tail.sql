-- One-off migration for dwp #140 (a foil's tail, or stabilizer, as gear).
--
-- Run it once against the database (DWP_DB is the directory holding
-- quack-init.sql, e.g. ~/.config/duckq/dwp), BEFORE deploying the new
-- publish, which reads dwlist_resolved.tail:
--
--   cd "$DWP_DB" && duckdb --init quack-init.sql < .../db/migrate-tail.sql
--
-- It adds the 'tail' gear kind, says every activity that takes a foil
-- takes a tail too, and rebuilds dwlist_resolved with a tail column next
-- to board and foil. Keep the seed rows in step with db/schema.sql.
--
-- Re-running it is harmless: the seeds are INSERT OR IGNORE and the view
-- is CREATE OR REPLACE.

use dwp;

begin;

INSERT OR IGNORE INTO gear_kinds (kind, "name") VALUES ('tail', 'Tail');

INSERT OR IGNORE INTO activity_kinds (activity, kind)
SELECT activity, 'tail' FROM activity_kinds WHERE kind = 'foil';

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
