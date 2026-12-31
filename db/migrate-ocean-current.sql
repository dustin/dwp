-- dwp #238, #240, #241, #257: ocean current along the runs, each run's current
-- and its minutes (db/current-ingest), and the route forecast view the
-- pages read. Run once with duckq before deploying the code that uses them;
-- schema.sql has them too. Safe to run again (a database that ran an
-- earlier version gets what it lacks).
CREATE TABLE IF NOT EXISTS ocean_current(
  area VARCHAR,
  model VARCHAR,
  issued TIMESTAMP WITH TIME ZONE,
  ts TIMESTAMP WITH TIME ZONE,
  day DATE,
  lat DOUBLE,
  lon DOUBLE,
  u DOUBLE,
  v DOUBLE
);

CREATE TABLE IF NOT EXISTS run_current(
  dwid UUID,
  label VARCHAR,
  along_kn DOUBLE,
  cross_kn DOUBLE,
  speed_kn DOUBLE,
  minutes INTEGER,
  final BOOLEAN,
  computed_at TIMESTAMP WITH TIME ZONE
);

CREATE TABLE IF NOT EXISTS run_current_minutes(
  dwid UUID,
  ts TIMESTAMP WITH TIME ZONE,
  along_kn DOUBLE,
  cross_kn DOUBLE,
  hind BOOLEAN
);

ALTER TABLE run_current_minutes ADD COLUMN IF NOT EXISTS u_kn DOUBLE;
ALTER TABLE run_current_minutes ADD COLUMN IF NOT EXISTS v_kn DOUBLE;

CREATE TABLE IF NOT EXISTS run_current_grid(
  dwid UUID,
  ts TIMESTAMP WITH TIME ZONE,
  lat DOUBLE,
  lon DOUBLE,
  u_kn DOUBLE,
  v_kn DOUBLE,
  hind BOOLEAN
);

CREATE OR REPLACE VIEW current_forecast AS
with r(site, heading, la0, la1, lo0, lo1) as (
  values ('kihei', 170, 20.66, 20.80, -156.50, -156.43),
         ('maliko', 280, 20.92, 20.98, -156.46, -156.28)
),
f as (
  select lat, lon, ts, arg_max(u, issued) as u, arg_max(v, issued) as v
  from ocean_current where model = 'roms_hiig' group by all
)
select r.site, f.ts, (f.ts at time zone 'Pacific/Honolulu')::date as day,
       round(avg(f.u * sin(radians(r.heading)) + f.v * cos(radians(r.heading))), 2) as along_kn,
       round(avg(abs(f.u * cos(radians(r.heading)) - f.v * sin(radians(r.heading)))), 2) as cross_kn
from f join r on f.lat between r.la0 and r.la1 and f.lon between r.lo0 and r.lo1
group by all;
