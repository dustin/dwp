-- One rider's run list, crashes, buoy snapshots and rides with other
-- riders, for the web.
--
-- publish runs this once per rider with the rider variable set:
--
--   mkdir -p dwlists
--   duckdb --init quack-init.sql -cmd "set variable rider = 'dustin';" < export-lists.sql
--
-- It writes CSVs to dwlists/ (publish swaps in a temp dir) with the CLI's
-- .output, so on whichever host runs it, not the database's (where COPY ... TO
-- would write through quack), and publish uploads the files to
-- runs/rider=<rider>/ on the CDN.

use dwp;
.mode csv
.separator "," "\n"
.headers on
.nullvalue ""

SELECT CASE WHEN getvariable('rider') IS NULL
  THEN error('set variable rider first') END AS rider_check;
-- Crash export

.output "dwlists/crashes.csv"
SELECT
    dwid,
    ts,
    date,
    time,
    lat,
    lon,
    speed,
    avg_speed
FROM (
    SELECT
        dwid,
        ts,
        date,
        time,
        lat,
        lon,
        speed,

        AVG(speed) OVER (
            PARTITION BY dwid
            ORDER BY ts
            RANGE BETWEEN INTERVAL 15 SECOND PRECEDING AND CURRENT ROW
        ) AS avg_speed,

        MIN(ts) OVER (PARTITION BY dwid) AS min_ts,
        MAX(ts) OVER (PARTITION BY dwid) AS max_ts,

        LAG(speed) OVER (PARTITION BY dwid ORDER BY ts) AS prev_speed
    FROM run_points
    WHERE dwid IN (SELECT id FROM dwlist WHERE rider = getvariable('rider'))
) t
WHERE
    avg_speed > 15  -- average speed still “high”
    AND speed < 5   -- current speed is “low”

    AND COALESCE(prev_speed, 0) >= 5

    AND ts > (min_ts + INTERVAL '5' MINUTE)
    AND ts < (max_ts - INTERVAL '5' MINUTE)
ORDER BY
    ts;
.output

-- Run buoy snapshots
--
-- Buoy conditions at each North Shore run's midpoint
--
-- The buoy page compares every North Shore run against current conditions.
-- Fetching each run's whole day of buoy data in the browser takes a request
-- pair per run, so export just the reading nearest each run's midpoint here:
-- the nearest spectrum (one row per frequency bin) and the nearest NDBC
-- standard report (swell_partition rank 1), each within 3 hours. A run with
-- neither still gets one row of nulls, so the page can tell "no buoy data"
-- from "not exported yet". Mirrors fetchBuoySnapshot in web/lib/components/data.js.

.output "dwlists/run_buoy.csv"
  with runs as (
    select id as dwid, to_timestamp(ts + duration_sec / 2) as mid
    from dwlist_resolved
    where region = 'Maui North Shore'
      and rider = getvariable('rider')
      -- BUOY_DATA_START in web/lib/components/data.js
      and to_timestamp(ts) >= TIMESTAMPTZ '2026-07-22 00:00:00-10'
  ),
  slots as (select distinct ts from swell_spectrum where site = 'pauwela'),
  reports as (select * from swell_partition where site = 'pauwela' and rank = 1),
  nearest_spectrum as (
    select r.dwid, arg_min(s.ts, (abs(epoch(s.ts) - epoch(r.mid)), s.ts)) as spectrum_ts
    from runs r
    join slots s on s.ts between r.mid - interval 3 hour and r.mid + interval 3 hour
    group by r.dwid
  ),
  nearest_report as (
    select r.dwid, arg_min(p, (abs(epoch(p.ts) - epoch(r.mid)), p.ts)) as p
    from runs r
    join reports p on p.ts between r.mid - interval 3 hour and r.mid + interval 3 hour
    group by r.dwid
  )
  select
    r.dwid,
    ns.spectrum_ts,
    -- When that spectrum was sampled: NDBC stamps it 4 minutes after the :56
    -- report, but until that report is out the slot holds the :26 sample
    -- (spectrumSampleTime in data.js).
    case
      when ns.spectrum_ts is null then null
      when not exists (select 1 from reports q where q.ts = ns.spectrum_ts - interval 4 minute)
       and exists (select 1 from reports q where q.ts = ns.spectrum_ts - interval 34 minute)
        then ns.spectrum_ts - interval 34 minute
      else ns.spectrum_ts - interval 4 minute
    end as sample_ts,
    s.freq, s.energy, s.direction, s.r1,
    nr.p.ts as primary_ts,
    nr.p.period as primary_period,
    nr.p.direction as primary_direction,
    nr.p.height as primary_height,
    nr.p.energy as primary_energy,
    nr.p.surfline_kj as primary_surfline_kj
  from runs r
  left join nearest_spectrum ns using (dwid)
  left join swell_spectrum s on s.site = 'pauwela' and s.ts = ns.spectrum_ts
  left join nearest_report nr using (dwid)
  order by r.dwid, s.freq;
.output

-- Rode together
--
-- Other riders' runs that went with each of this rider's runs: same start
-- beach, overlapping in time by at least ten minutes, both of them
-- downwinds. The web reads this to link a run to the cross-rider
-- comparison (compare.html?r2=...), instead of fetching every rider's
-- list to look for overlaps.

.output "dwlists/together.csv"
  select
    a.id,
    b.rider as other_rider,
    b.id as other_id,
    round(least(a.ts + a.duration_sec, b.ts + b.duration_sec) - greatest(a.ts, b.ts)) as overlap_sec
  from dwlist a
  join dwlist b
    on b.rider <> a.rider
   and b.start_pos = a.start_pos
   and b.ts < a.ts + a.duration_sec
   and a.ts < b.ts + b.duration_sec
  left join riders r on r.rider = b.rider
  where a.rider = getvariable('rider')
    and r.together is not false
    and a.downwind and b.downwind
    and least(a.ts + a.duration_sec, b.ts + b.duration_sec) - greatest(a.ts, b.ts) >= 600
  order by a.ts, overlap_sec desc;
.output

-- The rider's gear (dwp #99/#100), for the apps' gear pickers: every piece
-- they have, most recently ridden first, with how many runs took it, the
-- last one's ts (epoch seconds), the activities it was ridden for
-- (comma separated slugs) and the activities it's for (gear_activities,
-- dwp #117: comma separated slugs, empty for every activity), which the
-- pickers keep it to.

.output "dwlists/gear.csv"
  SELECT
    g.kind,
    g."name",
    coalesce(g.retired, false) AS retired,
    count(l.id) AS runs,
    max(l.ts) AS last_ts,
    array_to_string(list_sort(list_distinct(list(l.activity))), ',') AS activities,
    coalesce((SELECT string_agg(ga.activity, ',' ORDER BY ga.activity)
                FROM gear_activities ga WHERE ga.gear_id = g.id), '') AS "for"
  FROM gear g
  LEFT JOIN run_gear rg ON rg.gear_id = g.id
  LEFT JOIN dwlist l ON l.id = rg.dwid
  WHERE g.rider = getvariable('rider')
  GROUP BY g.id, g.kind, g."name", g.retired
  ORDER BY last_ts DESC NULLS LAST, g.kind, g."name";
.output

-- The List

.output "dwlists/runs.csv"
  SELECT
    dr.*,
    -- Lifetime distance *before* this run (0 for the first one), not
    -- including it -- so a run's own distance_km carries it from this
    -- reading up to the next run's odometer_km. Downwinds only: a run that
    -- wasn't one adds nothing (dwp #98). Each activity has its own
    -- (Dustin 2026-12-26, #156), as the achievements' Total distance does.
    COALESCE(SUM(CASE WHEN dr.downwind THEN dr.distance_km ELSE 0 END) OVER (
      PARTITION BY coalesce(dr.activity, 'sup_foil')
      ORDER BY dr.ts
      ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
    ), 0) AS odometer_km,
    -- False for runs entered by hand (import-manual.sql): no trackpoints,
    -- so the web draws an approximate route between the beaches, which
    -- are placed at the beach outlines' centers.
    -- A run whose whole route is synthesized (synth_points, no dws rows)
    -- still has a track: another rider's, when the recorder saved none.
    EXISTS (SELECT 1 FROM dws WHERE dws.dwid = dr.id)
      OR EXISTS (SELECT 1 FROM synth_points s WHERE s.dwid = dr.id) AS has_track,
    ST_Y(ST_Centroid(bs.geom)) AS start_lat,
    ST_X(ST_Centroid(bs.geom)) AS start_lon,
    ST_Y(ST_Centroid(be.geom)) AS end_lat,
    ST_X(ST_Centroid(be.geom)) AS end_lon,
    wind_stats.avg_wavg,
    wind_stats.max_wavg,
    wind_stats.avg_wgust,
    wind_stats.max_wgust,
    wind_stats.avg_wdir,
    -- The phone's health extras for the run's workout, if any
    -- (run_health_match): zones are the ones it was recorded with.
    rh.resting_hr,
    rh.hr_recovery,
    rh.active_kcal,
    rh.water_temp_c,
    rh.effort,
    rh.zones AS hr_zones,
    rh.source AS health_source,
    hh.hr_hist,
    rr.recorder,
    rp.pins,
    -- Every kind of the run's gear as JSON {kind: name} (dwp #187), board,
    -- foil and tail too, for the apps' Equipment pages: a kind added to
    -- gear_kinds shows with no new column.
    gg.gear,
    -- A run whose whole route is synthesized (has_track above): what its
    -- synth_points say the route is (their source), which the run page
    -- shows. Null for every other run.
    CASE WHEN NOT EXISTS (SELECT 1 FROM dws WHERE dws.dwid = dr.id)
         THEN (SELECT any_value(s.source) FROM synth_points s WHERE s.dwid = dr.id)
    END AS borrowed_route
  FROM dwlist_resolved dr
  LEFT JOIN run_health_match rh ON rh.dwid = dr.id
  LEFT JOIN (
    SELECT dwid, json_group_object(kind, "name")::VARCHAR AS gear
    FROM (
      SELECT rg.dwid, g.kind, g."name"
      FROM run_gear rg JOIN gear g ON g.id = rg.gear_id
      WHERE rg.dwid IN (SELECT id FROM dwlist WHERE rider = getvariable('rider'))
      QUALIFY row_number() OVER (PARTITION BY rg.dwid, g.kind ORDER BY g.id) = 1
    )
    GROUP BY dwid
  ) gg ON gg.dwid = dr.id
  -- What the recording app saw (run_recorder), only for runs with a GPS
  -- gap: JSON [{t, kind, detail, until, beats}], t and until epoch seconds,
  -- for the run page's gaps note.
  LEFT JOIN (
    SELECT dwid, to_json(list({'t': epoch(ts), 'kind': kind, 'detail': detail,
                              'until': epoch(until_ts), 'beats': beats} ORDER BY ts))::VARCHAR AS recorder
    FROM run_recorder
    WHERE dwid IN (SELECT id FROM dwlist WHERE rider = getvariable('rider'))
    GROUP BY dwid
    HAVING bool_or(kind = 'gap')
  ) rr ON rr.dwid = dr.id
  -- The run's pins as the rider wants them (run_pins_shown, dwp #192):
  -- JSON [{id, t, lat, lon, name, note, moved, added, icon, description, on_track}],
  -- t epoch seconds, note the title,
  -- for the run page's map and its Pins editor.
  LEFT JOIN (
    SELECT dwid, to_json(list({'id': pin, 't': epoch(ts), 'lat': lat, 'lon': lon, 'name': "name",
                               'note': note, 'moved': moved, 'added': added, 'icon': icon,
                               'description': description, 'on_track': on_track} ORDER BY ts))::VARCHAR AS pins
    FROM run_pins_shown
    WHERE dwid IN (SELECT id FROM dwlist WHERE rider = getvariable('rider'))
    GROUP BY dwid
  ) rp ON rp.dwid = dr.id
  -- Seconds at each heart rate, "bpm:seconds bpm:seconds ...", so the
  -- rider page can show time in zones for every run (hr-zones.js
  -- histZones) without each track. A reading holds until the next one, at
  -- most 10 s, as on the run page (timeInZones).
  LEFT JOIN (
    SELECT dwid, string_agg(concat(hr, ':', secs), ' ' ORDER BY hr) AS hr_hist
    FROM (
      SELECT dwid, hr, round(sum(dt))::int AS secs
      FROM (
        SELECT d.dwid, d.hr,
          least(10, greatest(0, lead(d.tsi) OVER (PARTITION BY d.dwid ORDER BY d.tsi) - d.tsi)) AS dt
        -- dws with run_points' trims, not run_points itself: a semi-join
        -- doesn't reach below its windows, and its synthesized points have
        -- no heart rate.
        FROM dws d
        LEFT JOIN run_trims t ON t.dwid = d.dwid
        WHERE d.dwid IN (SELECT id FROM dwlist WHERE rider = getvariable('rider'))
          AND (t.start_ts IS NULL OR d.ts >= t.start_ts)
          AND (t.end_ts IS NULL OR d.ts <= t.end_ts)
      )
      WHERE hr BETWEEN 30 AND 250
      GROUP BY dwid, hr
    )
    WHERE secs > 0
    GROUP BY dwid
  ) AS hh ON hh.dwid = dr.id
  -- Left joins: a run away from any known beach has none (run-stats.sql).
  LEFT JOIN beaches bs ON bs.id = dr.start_pos
  LEFT JOIN beaches be ON be.id = dr.end_pos
  LEFT JOIN (
    SELECT
      dr2.id AS dwlist_id,
      AVG(w.wavg) AS avg_wavg,
      MAX(w.wavg) AS max_wavg,
      AVG(w.wgust) AS avg_wgust,
      MAX(w.wgust) AS max_wgust,
      -- Circular mean for wind direction
      CASE
      WHEN AVG(sin(radians(w.wdir))) = 0 AND AVG(cos(radians(w.wdir))) = 0 THEN NULL
      ELSE MOD(
          CAST(degrees(atan2(
          AVG(sin(radians(w.wdir))),
          AVG(cos(radians(w.wdir)))
          )) + 360 AS INTEGER),
          360
      )
      END AS avg_wdir
    FROM dwlist_resolved dr2
    LEFT JOIN wind w ON (
      w.site = CASE
        WHEN dr2.region = 'Kihei' THEN 'kihei'
        WHEN dr2.region = 'Maui North Shore' THEN 'hookipa'
      END
      AND w.ts >= to_timestamp(dr2.ts - 30 * 60)
      AND w.ts <= to_timestamp(dr2.ts + dr2.duration_sec)
    )
    WHERE dr2.region IN ('Kihei', 'Maui North Shore')
    GROUP BY dr2.id
  ) AS wind_stats ON dr.id = wind_stats.dwlist_id
  WHERE dr.rider = getvariable('rider');
.output
