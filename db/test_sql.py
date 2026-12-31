"""auto-trim.sql (#137), restat --nearest-land (#128) and course times
(run-stats.sql, #138) against a scratch
database made from schema.sql. Needs the duckdb CLI (2.0) on PATH, as
db's nix shell has it; skipped without one.

    python3 -m unittest db/test_sql.py
"""

import importlib.machinery
import importlib.util
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import dwp_publish  # noqa: E402

_loader = importlib.machinery.SourceFileLoader("restat", os.path.join(HERE, "restat"))
_spec = importlib.util.spec_from_loader("restat", _loader)
restat = importlib.util.module_from_spec(_spec)
_loader.exec_module(restat)

SCHEMA = open(os.path.join(HERE, "schema.sql")).read()
AUTO_TRIM = open(os.path.join(HERE, "auto-trim.sql")).read()

LAND = (20.90, -156.40)   # a point on land: nearest land is itself
T0 = 1797377400           # 2026-12-15 13:30 HST

A, B, C, D, E = (f"00000000-0000-0000-0000-00000000000{i}" for i in range(1, 6))


def off(m):
    """A point m meters north of LAND, nearest land LAND (0: on land)."""
    return (LAND[0] + m / 111195.0, LAND[1], *LAND)


@unittest.skipUnless(shutil.which("duckdb"), "no duckdb CLI")
class DbTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.db = os.path.join(self.dir.name, "t.duckdb")
        self.sql(SCHEMA)

    def tearDown(self):
        self.dir.cleanup()

    def sql(self, sql):
        """Run sql in one session; the last result's rows."""
        r = subprocess.run(["duckdb", self.db, "-bail", "-json"], input=sql,
                           capture_output=True, text=True)
        if r.returncode != 0 or "Error" in r.stderr:
            raise RuntimeError(r.stderr)
        rows = dwp_publish.all_json(r.stdout)
        return rows[-1] if rows else []

    def track(self, dwid, points, step=10):
        """Trackpoints step s apart: (lat, lon, nearest lat, nearest lon)."""
        vals = ",\n".join(
            f"(to_timestamp({T0 + i * step}), {la}, {lo}, {nla}, {nlo}, '{dwid}')"
            for i, (la, lo, nla, nlo) in enumerate(points))
        self.sql(f"insert into dws (ts, lat, lon, nearest_land_lat, nearest_land_lon, dwid) values {vals};")

    def trims(self):
        return {r["dwid"]: (r["s"], r["e"], r["reason"]) for r in self.sql(
            "select dwid::varchar as dwid, epoch(start_ts) - " + str(T0) + " as s, epoch(end_ts) - "
            + str(T0) + " as e, reason from run_trims order by dwid;")}

    def auto_trim(self, *dwids):
        ids = ", ".join(f"('{d}'::uuid)" for d in dwids)
        self.sql(f"create temp table restat as select * from (values {ids}) v(dwid);\n{AUTO_TRIM}")


class AutoTrimTest(DbTest):
    def test_trims_both_ends_on_land(self):
        # 3 points on land, 10 out at sea, 2 on land again
        self.track(A, [off(0)] * 3 + [off(500)] * 10 + [off(0), off(10)])
        self.auto_trim(A)
        self.assertEqual(self.trims(), {A: (30, 120, "auto: on land")})

    def test_only_the_end_that_is_on_land(self):
        self.track(A, [off(500)] * 10 + [off(0)] * 3)
        self.auto_trim(A)
        self.assertEqual(self.trims(), {A: (None, 90, "auto: on land")})

    def test_sand_within_25_m_counts_as_land(self):
        self.track(A, [off(20)] * 2 + [off(30)] * 10)
        self.auto_trim(A)
        self.assertEqual(self.trims(), {A: (20, None, "auto: on land")})

    def test_leaves_alone(self):
        self.track(A, [off(500)] * 10)                      # never on land
        self.track(B, [off(0)] * 10)                        # never leaves it
        self.track(C, [off(0)] * 3 + [off(500)] * 6 + [off(0)])  # 50 s left: under a minute
        self.track(D, [off(0)] * 3 + [off(500)] * 10)       # trimmed by hand already
        self.sql(f"insert into run_trims values ('{D}', null, to_timestamp({T0 + 60}), '!trim by @d', now());")
        self.track(E, [off(0)] * 3 + [off(500)] * 10)       # not in restat
        self.auto_trim(A, B, C, D)
        self.assertEqual(self.trims(), {D: (None, 60, "!trim by @d")})

    def test_undone_trim_stays_undone(self):
        # !trim undo leaves a row with neither end (run_edits.trim): no auto trim again
        self.track(A, [off(0)] * 3 + [off(500)] * 10)
        self.sql(f"insert into run_trims values ('{A}', null, null, '!trim undo by @d', now());")
        self.auto_trim(A)
        self.assertEqual(self.trims(), {A: (None, None, "!trim undo by @d")})
        n = self.sql(f"select count(*) as n from run_points where dwid = '{A}';")
        self.assertEqual(n[0]["n"], 13)  # every point counts


class NearestLandTest(DbTest):
    """restat --nearest-land: nearest_land_sql's statements, then the auto trim."""

    def statements(self, batch, near):
        pts = [{"lat": la, "lon": lo} for (la, lo) in near]
        with mock.patch.object(dwp_publish, "duckdb", return_value=pts), \
             mock.patch("nearest_land.nearest_land", return_value=near):
            return restat.nearest_land_sql(batch)

    def test_recomputes_and_redoes_auto_trims_only(self):
        # A was auto trimmed at both ends; the new coastline puts its first
        # points in the water. B's trim was made by hand and stays.
        a = [off(1)] * 3 + [off(500)] * 10 + [off(0)] * 2
        self.track(A, a)
        self.track(B, [off(0)] * 3 + [off(500)] * 10)
        self.auto_trim(A)
        self.sql(f"insert into run_trims values ('{B}', to_timestamp({T0 + 10}), null, '!trim by @d', now());")
        first = (a[0][0], a[0][1])
        sea = (LAND[0] - 1.0, LAND[1])  # the new nearest land, far away
        near = {(la, lo): (nla, nlo) for (la, lo, nla, nlo) in a}
        near[first] = sea
        sql = self.statements([A, B], near)
        self.sql(sql + f"\ncreate temp table restat as select * from (values ('{A}'::uuid), ('{B}'::uuid)) v(dwid);\n"
                 + AUTO_TRIM)
        got = self.sql(f"select count(*) as n from dws where dwid = '{A}' and nearest_land_lat = {sea[0]};")
        self.assertEqual(got[0]["n"], 3)
        self.assertEqual(self.trims(), {A: (None, 120, "auto: on land"), B: (10, None, "!trim by @d")})

    def test_a_point_with_no_answer_stops_the_batch(self):
        self.track(A, [off(0)] * 3 + [off(500)] * 10)
        self.auto_trim(A)
        sql = self.statements([A], {LAND: LAND})  # the sea points have none
        with self.assertRaisesRegex(RuntimeError, "trackpoints have no nearest land"):
            self.sql("begin;\n" + sql + "\ncommit;")
        self.assertEqual(self.trims()[A][2], "auto: on land")  # nothing changed


def wkb(kind, pts):
    """Little-endian WKB of a point (kind 1) or line (kind 2), pts (lon, lat)."""
    head = b"\x01" + struct.pack("<I", kind)
    if kind == 1:
        return (head + struct.pack("<2d", *pts[0])).hex()
    return (head + struct.pack("<I", len(pts)) + b"".join(struct.pack("<2d", *p) for p in pts)).hex()


M, H = "00000000-0000-0000-0000-0000000000a1", "00000000-0000-0000-0000-0000000000a2"
LAT = 20.95


def line_at(lon):
    """A line across the course (north-south) at lon."""
    return wkb(2, [(lon, LAT - 0.02), (lon, LAT + 0.02)])


class CourseTest(DbTest):
    """Course times: M's start line at -156.38, H's finish line at -156.45."""

    def stats(self, lines, *dwids):
        beaches = [{"id": M, "wkb": wkb(1, [(-156.36, LAT)])}, {"id": H, "wkb": wkb(1, [(-156.47, LAT)])}]

        def fake(sql, **kw):
            return lines if "beach_lines" in sql else beaches
        with mock.patch.object(dwp_publish, "duckdb", side_effect=fake):
            sql = dwp_publish.run_stats_sql(list(dwids))
        self.sql(sql)

    def ride(self, dwid, lons, step=10, metres=1000):
        self.sql(f"insert into dwlist (id, rider) values ('{dwid}', 'd');")
        vals = ",\n".join(f"({T0 + i * step}, to_timestamp({T0 + i * step}), {LAT}, {lo}, 10, {i * metres}, '{dwid}')"
                          for i, lo in enumerate(lons))
        self.sql(f"insert into dws (tsi, ts, lat, lon, speed, distance, dwid) values {vals};")

    def course(self, dwid):
        r = self.sql(f"select epoch(course_start) - {T0} as s, epoch(course_end) - {T0} as e, "
                     f"course_sec, course_distance from dwlist where id = '{dwid}';")[0]
        return r["s"], r["e"], r["course_sec"], r["course_distance"]

    LINES = [{"beach": M, "kind": "start", "wkb": line_at(-156.38)},
             {"beach": H, "kind": "finish", "wkb": line_at(-156.45)}]
    # Out past the start line, back over it, then on to the finish:
    # start line crossings at 15 s, 25 s (back) and 35 s; the finish at 105 s.
    WEST = [-156.365, -156.375, -156.385, -156.375, -156.385] + [-156.395 - 0.01 * i for i in range(8)]

    def test_times_from_the_last_start_crossing_to_the_finish(self):
        self.ride(A, self.WEST)
        self.stats(self.LINES, A)
        s, e, sec, dist = self.course(A)
        self.assertAlmostEqual(s, 35, places=3)
        self.assertAlmostEqual(e, 105, places=3)
        self.assertAlmostEqual(sec, 70, places=3)
        self.assertAlmostEqual(dist, 7000, places=1)

    def test_no_lines_no_time(self):
        self.ride(A, self.WEST)
        self.stats(self.LINES[:1], A)  # H has no finish line
        self.assertEqual(self.course(A), (None, None, None, None))

    def test_the_other_way_uses_the_other_beaches_lines(self):
        self.ride(A, list(reversed(self.WEST)))  # H to M: H has no start line
        self.stats(self.LINES, A)
        self.assertEqual(self.course(A), (None, None, None, None))
        lines = [{"beach": H, "kind": "start", "wkb": line_at(-156.45)},
                 {"beach": M, "kind": "finish", "wkb": line_at(-156.38)}]
        self.stats(lines, A)
        s, e, sec, _ = self.course(A)
        # backwards: over H's start line at 15 s, M's finish line at 85 s
        self.assertAlmostEqual(s, 15, places=3)
        self.assertAlmostEqual(e, 85, places=3)

    def test_finish_before_any_start_doesnt_count(self):
        # never crosses the start line
        self.ride(A, [-156.39 - 0.01 * i for i in range(9)])
        self.stats(self.LINES, A)
        self.assertEqual(self.course(A), (None, None, None, None))

    def test_one_line_for_start_and_finish(self):
        # #159: a loop from M and back over M's one line, with a wobble at
        # it on the way out (15 s, 25 s, 35 s) and on the way back.
        lines = [{"beach": M, "kind": "start", "wkb": line_at(-156.38)},
                 {"beach": M, "kind": "finish", "wkb": line_at(-156.38)}]
        out = [-156.365, -156.375, -156.385, -156.375, -156.385, -156.395, -156.405]
        back = [-156.395, -156.385, -156.375, -156.385, -156.375, -156.365]
        self.ride(A, out + back, metres=250)  # the wobbles are 250 m apart
        self.stats(lines, A)
        s, e, sec, dist = self.course(A)
        # the first finish crossing with a start at least 1 km of track
        # before it, back at 85 s; the last such start, out at 35 s
        self.assertAlmostEqual(s, 35, places=3)
        self.assertAlmostEqual(e, 85, places=3)
        self.assertAlmostEqual(dist, 1250, places=1)


if __name__ == "__main__":
    unittest.main()


class BorrowedRouteTest(DbTest):
    """A run whose readings say nothing about its rider's speed: every one
    excluded (speed_exclusions), or the whole route synthesized
    (synth_points only, Marie's 2026-12-13 run on Dustin's track)."""

    stats, ride, LINES = CourseTest.stats, CourseTest.ride, CourseTest.LINES

    EAST = [-156.36 - 0.01 * i for i in range(12)]

    def stat(self, dwid, col):
        return self.sql(f"select {col} as v from dwlist where id = '{dwid}';")[0]["v"]

    def test_every_reading_excluded_leaves_no_top_speed(self):
        self.ride(A, self.EAST)
        self.sql(f"update dwlist set max_speed_kmh = 99 where id = '{A}';"
                 f"insert into speed_exclusions (dwid, ts, speed) select dwid, ts, speed from dws where dwid = '{A}';")
        self.stats([], A)
        self.assertIsNone(self.stat(A, "max_speed_kmh"))

    def test_a_wholly_synthesized_route_has_distance_and_time_but_no_speeds(self):
        self.ride(A, self.EAST, metres=500)
        self.sql(f"""update dws set speed = 30 where dwid = '{A}';
            insert into synth_points (dwid, tsi, ts, lat, lon, distance, source)
            select dwid, tsi, ts, lat, lon, distance, 'someone else''s track' from dws where dwid = '{A}';
            delete from dws where dwid = '{A}';""")
        self.stats(self.LINES, A)
        r = self.sql(f"""select distance_km, duration_sec, max_speed_kmh, avg_speed_kmh, max_speed_1k,
                                distance_on_foil, longest_segment_distance, paddle_up_count,
                                max_distance, course_sec, min_foiling_hr
                         from dwlist where id = '{A}';""")[0]
        self.assertAlmostEqual(r.pop("distance_km"), 5.5)
        self.assertAlmostEqual(r.pop("duration_sec"), 110)
        self.assertEqual(set(r.values()), {None}, r)


class ResolvedViewTest(DbTest):
    """dwlist_resolved has one region, the start beach's (dwp #157)."""

    def test_one_region_column(self):
        cols = [r["column_name"] for r in self.sql(
            "select column_name from information_schema.columns "
            "where table_name = 'dwlist_resolved' order by ordinal_position;")]
        self.assertEqual([c for c in cols if c.startswith("region")], ["region"])
        self.assertEqual(len(cols), len(set(cols)))
        self.sql("insert into beaches (id, name, region) values ('" + A + "', 'Maliko', 'Maui North Shore');"
                 "insert into dwlist (id, rider, start_pos) values ('" + B + "', 'dustin', '" + A + "');")
        self.assertEqual(self.sql("select region from dwlist_resolved;"), [{"region": "Maui North Shore"}])


class RunCheckDiffsTest(DbTest):
    """run_check_diffs lists what a phone computed that the database didn't (dwp #195)."""

    def test_only_real_differences(self):
        self.sql(f"insert into dwlist (id, rider, ts, distance_km, max_speed_kmh, start_pos, course_start) "
                 f"values ('{B}', 'dustin', 1000.5, 17.88, 27.3, '{A}', to_timestamp(1100));"
                 f"insert into app_uploads values ('u1', 'dustin', '{B}', now());"
                 "insert into app_run_checks values (1, 'u1', 'dustin', 'd', 1, 'iphone/1', '"
                 '{"ts": 1000.5, "distance_km": 17.8800000001, "max_speed_kmh": 28.0, "start_pos": "' + A.upper()
                 + '", "course_start": 1100.0, "course_sec": null, "paddle_up_count": 3}' + "', to_timestamp(0));")
        got = self.sql("select stat, phone, server, edited from run_check_diffs order by stat;")
        self.assertEqual(got, [{"stat": "max_speed_kmh", "phone": "28.0", "server": "27.3", "edited": False},
                               {"stat": "paddle_up_count", "phone": "3", "server": None, "edited": False}])
        # a hand trim since: the difference may be explained
        self.sql(f"insert into run_trims values ('{B}', to_timestamp(1000), null, 'app', now());")
        self.assertTrue(all(r["edited"] for r in self.sql("select edited from run_check_diffs;")))


class SchemaCheckTest(DbTest):
    """schema_check names the migrations a database still needs (dwp #153)."""

    def test_schema_sql_needs_none(self):
        import schema_check
        self.assertEqual(schema_check.missing(self.sql(schema_check.check_sql() + ";")), [])

    def test_names_what_is_missing(self):
        import schema_check
        required = [("migrate-a.sql", "matrix_imports", None),
                    ("migrate-b.sql", "riders", "track_source"),
                    ("migrate-c.sql", "riders", "rider")]
        with mock.patch.object(schema_check, "REQUIRED", required):
            self.sql("drop table matrix_imports; alter table riders drop column track_source;")
            self.assertEqual(schema_check.missing(self.sql(schema_check.check_sql() + ";")),
                             ["migrate-a.sql", "migrate-b.sql"])
        self.assertIn("db/migrate-a.sql", schema_check.message(["migrate-a.sql"]))

    def test_every_migration_is_checked(self):
        import schema_check
        files = {f for f in os.listdir(HERE) if f.startswith("migrate-") and f.endswith(".sql")}
        self.assertEqual(files, {m for m, _, _ in schema_check.REQUIRED})


CASES = os.path.join(os.path.dirname(HERE), "testcases")


class FoilIslandsCaseTest(DbTest):
    """testcases/foil-islands.json against run-stats.sql (dwp #151): the
    same cases the web and both apps run."""

    def test_cases(self):
        with open(os.path.join(CASES, "foil-islands.json")) as f:
            doc = json.load(f)
        self.assertEqual(doc["rule"], {"foil_kmh": 11, "bridge_s": 15, "paddle_up_s": 30, "min_up_s": 15})
        for i, case in enumerate(doc["cases"]):
            with self.subTest(case["name"]):
                dwid = f"00000000-0000-0000-0001-{i:012d}"
                self.sql(f"insert into dwlist (id, rider) values ('{dwid}', 'd');")
                vals = ",\n".join(f"({T0 + t}, to_timestamp({T0 + t}), {LAND[0]}, {LAND[1]}, {v}, {m}, '{dwid}')"
                                  for t, v, m in case["points"])
                self.sql(f"insert into dws (tsi, ts, lat, lon, speed, distance, dwid) values {vals};")
                with mock.patch.object(dwp_publish, "duckdb", return_value=[]):
                    sql = dwp_publish.run_stats_sql([dwid])
                self.sql(sql)
                got = self.sql(f"select duration_on_foil as foil_s, distance_on_foil as foil_m, "
                               f"longest_segment_distance as longest_up_m, coalesce(paddle_up_count, 0) as paddle_ups, "
                               f"epoch(longest_segment_start) - {T0} as ls, epoch(longest_segment_end) - {T0} as le "
                               f"from dwlist where id = '{dwid}';")[0]
                e = case["expect"]
                self.assertEqual((got["foil_s"], got["foil_m"], got["longest_up_m"], got["paddle_ups"]),
                                 (e["foil_s"], e["foil_m"], e["longest_up_m"], e["paddle_ups"]))
                longest = max(e["islands"], key=lambda s: s[1] - s[0])
                self.assertEqual([got["ls"], got["le"]], longest)


class BestKmCaseTest(DbTest):
    """testcases/best-km.json against run-stats.sql (dwp #246): the same
    cases web/tests/shared-cases-test.mjs runs on fastest-km.js."""

    def test_cases(self):
        with open(os.path.join(CASES, "best-km.json")) as f:
            doc = json.load(f)
        self.assertEqual(doc["rule"], {"km_m": 1000, "jump_m": 50, "jump_mps": 30})
        for i, case in enumerate(doc["cases"]):
            with self.subTest(case["name"]):
                dwid = f"00000000-0000-0000-0002-{i:012d}"
                self.sql(f"insert into dwlist (id, rider) values ('{dwid}', 'd');")
                vals = ",\n".join(f"({T0 + t}, to_timestamp({T0 + t}), {LAND[0]}, {LAND[1]}, 10, {m}, '{dwid}')"
                                  for t, m in case["points"])
                self.sql(f"insert into dws (tsi, ts, lat, lon, speed, distance, dwid) values {vals};")
                with mock.patch.object(dwp_publish, "duckdb", return_value=[]):
                    sql = dwp_publish.run_stats_sql([dwid])
                self.sql(sql)
                got = self.sql(f"select max_speed_1k as v from dwlist where id = '{dwid}';")[0]["v"]
                if case["expect_kmh"] is None:
                    self.assertIsNone(got)
                else:
                    self.assertAlmostEqual(got, case["expect_kmh"], places=5)
