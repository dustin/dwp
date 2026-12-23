"""The bot's run edits against a scratch database made from db/schema.sql:
!gearfor (dwp #117), !trim undo of an auto trim (#137) and a run's
gear (#97), trim and top-speed glitch (#112) from the site. Needs the
duckdb CLI (2.0) on PATH, as the bot's nix env has it; skipped without one.

    cd bot && python3 -m unittest test_run_edits.py
"""

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_edits  # noqa: E402
import dwp_publish  # noqa: E402  (db/, put on the path by common)

SCHEMA = open(os.path.join(os.path.dirname(dwp_publish.__file__), "schema.sql")).read()
AUTO_TRIM = open(os.path.join(os.path.dirname(dwp_publish.__file__), "auto-trim.sql")).read()
GATOR = "00000000-0000-0000-0000-0000000000a1"
WALTERS = "00000000-0000-0000-0000-0000000000a2"
RUN = "00000000-0000-0000-0000-000000000001"
T0 = 1797377400


@unittest.skipUnless(shutil.which("duckdb"), "no duckdb CLI")
class EditTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.db = os.path.join(self.dir.name, "t.duckdb")
        self.sql(SCHEMA + f"""
            insert into gear values ('{GATOR}', 'dustin', 'board', 'Kalama Gator 105L', null),
                                    ('{WALTERS}', 'walter', 'board', 'Gator', null);""")
        self.mx = mock.Mock()
        self.patches = [mock.patch.object(run_edits, "query", self.query),
                        mock.patch.object(run_edits, "run", self.cli),
                        mock.patch.object(dwp_publish, "run")]
        for p in self.patches:
            p.start()

    def tearDown(self):
        for p in self.patches:
            p.stop()
        self.dir.cleanup()

    def sql(self, sql, json_out=False):
        r = subprocess.run(["duckdb", self.db, "-bail"] + (["-json"] if json_out else []),
                           input=sql, capture_output=True, text=True)
        if r.returncode != 0 or "Error" in r.stderr:
            raise RuntimeError(r.stderr)
        rows = dwp_publish.all_json(r.stdout) if json_out else []
        return rows[-1] if rows else []

    def query(self, sql, check=False):
        return self.sql(sql, json_out=True)

    def cli(self, cmd, env=None, cwd=None):
        """common.run of the duckdb CLI: its -c SQL on the scratch database."""
        sql = cmd[cmd.index("-c") + 1].replace("use dwp;", "")
        try:
            self.sql(sql)
            return True, ""
        except RuntimeError as e:
            return False, str(e)

    def said(self):
        return self.mx.notice.call_args.args[1]


class GearForTest(EditTest):
    def gear_for(self, name, slugs, rider="dustin"):
        run_edits.gear_for(self.mx, "!room", "$e", rider, "board", name, slugs)
        return [r["activity"] for r in self.query(
            f"select activity from gear_activities where gear_id = '{GATOR}' order by activity")]

    def test_sets_replaces_and_clears(self):
        self.assertEqual(self.gear_for("gator", ["sup_foil", "prone", "prone"]), ["prone", "sup_foil"])
        self.assertIn("(was every activity)", self.said())
        self.assertEqual(self.gear_for("Kalama Gator 105L", ["wing"]), ["wing"])
        self.assertEqual(self.gear_for("gator", ["any"]), [])
        self.assertTrue(self.said().endswith("is for every activity (was Wing)."), self.said())

    def test_reports_without_changing(self):
        self.gear_for("gator", ["sup"])
        self.assertEqual(self.gear_for("gator", None), ["sup"])
        self.assertEqual(self.said(), "Kalama Gator 105L is for SUP.")

    def test_refuses(self):
        self.assertEqual(self.gear_for("gator", ["nope"]), [])
        self.assertIn("no activity 'nope'", self.said())
        self.gear_for("orca", ["sup"])
        self.assertIn("dustin has no board matching 'orca'", self.said())

    def test_only_the_riders_own_gear(self):
        # walter's Gator is his: dustin's !gearfor reaches only dustin's
        self.gear_for("gator", ["sup"])
        rows = self.query(f"select count(*) as n from gear_activities where gear_id = '{WALTERS}'")
        self.assertEqual(rows[0]["n"], 0)


class TrimUndoTest(EditTest):
    def setUp(self):
        super().setUp()
        # 3 points on land (nearest land: themselves), then 17 at sea
        pts = ",".join(f"(to_timestamp({T0 + 10 * i}), {20.9 + (0 if i < 3 else 0.01)}, -156.4, "
                       f"20.9, -156.4, '{RUN}')" for i in range(20))
        self.sql(f"insert into dws (ts, lat, lon, nearest_land_lat, nearest_land_lon, dwid) values {pts};"
                 f"insert into run_trims values ('{RUN}', to_timestamp({T0 + 30}), null, 'auto: on land', now());")
        for name in ("latest", "summary"):
            p = mock.patch.object(run_edits, name, return_value=({} if name == "latest" else ("", "")))
            p.start()
            self.patches.append(p)
        # db_change without the stats (they need the beaches): the change and the auto trim
        def db_change(what, dwid, change, dwids, auto_trim=False):
            ids = ", ".join(f"('{d}'::uuid)" for d in dwids)
            return self.cli(["-c", change + f"create temp table restat as select * from (values {ids}) v(dwid);\n"
                             + (AUTO_TRIM if auto_trim else "")])
        self.patches.append(p := mock.patch.object(run_edits, "db_change", db_change))
        p.start()

    def trims(self):
        return [(r["s"], r["e"], r["reason"]) for r in self.query(
            f"select epoch(start_ts) - {T0} as s, epoch(end_ts) - {T0} as e, reason from run_trims")]

    def test_undo_of_an_auto_trim_sticks(self):
        run_edits.trim(self.mx, "!room", "$e", RUN, "dustin", "@d:x", undo=True)
        self.assertEqual(self.trims(), [(None, None, "!trim undo by @d:x")])
        self.assertIn("untrimmed", self.said())
        # restat --auto-trim afterwards leaves it untrimmed
        self.sql(f"create temp table restat as select '{RUN}'::uuid as dwid;\n" + AUTO_TRIM)
        self.assertEqual(self.trims(), [(None, None, "!trim undo by @d:x")])
        # and !trim shows it as not trimmed
        run_edits.trim(self.mx, "!room", "$e", RUN, "dustin", "@d:x")
        self.assertIn("is not trimmed", self.said())

    def test_auto_redoes_the_land_trim(self):
        run_edits.trim(self.mx, "!room", "$e", RUN, "dustin", "@d:x", end="1m")  # by hand
        run_edits.trim(self.mx, "!room", "$e", RUN, "dustin", "@d:x", auto=True)
        self.assertEqual(self.trims(), [(30, None, "auto: on land")])
        self.assertIn("auto trimmed to", self.said())
        # again after an undo too
        run_edits.trim(self.mx, "!room", "$e", RUN, "dustin", "@d:x", undo=True)
        run_edits.trim(self.mx, "!room", "$e", RUN, "dustin", "@d:x", auto=True)
        self.assertEqual(self.trims(), [(30, None, "auto: on land")])

    def test_auto_with_nothing_on_land(self):
        self.sql(f"update dws set lat = 21.0 where dwid = '{RUN}';")
        run_edits.trim(self.mx, "!room", "$e", RUN, "dustin", "@d:x", auto=True)
        self.assertEqual(self.trims(), [])
        self.assertIn("nothing on land at either end", self.said())

    def test_trim_again_after_undo(self):
        run_edits.trim(self.mx, "!room", "$e", RUN, "dustin", "@d:x", undo=True)
        run_edits.trim(self.mx, "!room", "$e", RUN, "dustin", "@d:x", end="1m")
        self.assertEqual(self.trims(), [(None, 130, "!trim by @d:x")])


    def test_from_the_app_only_on_the_riders_own_run(self):
        """dwp/api/trim (#142): undo and auto, as the bot's !trim does them."""
        self.sql(f"insert into dwlist (id, rider) values ('{RUN}', 'dustin');")
        said = []
        run_edits.app_trim({"trim": {"rider": "walter", "run": RUN, "action": "undo"}}, said.append)
        self.assertEqual(self.trims(), [(30, None, "auto: on land")])
        self.assertIn("isn't theirs", said[-1])
        run_edits.app_trim({"trim": {"rider": "dustin", "run": RUN, "action": "undo"}}, said.append)
        self.assertEqual(self.trims(), [(None, None, "app undo by dustin")])
        run_edits.app_trim({"trim": {"rider": "dustin", "run": RUN, "action": "auto"}}, said.append)
        self.assertEqual(self.trims(), [(30, None, "auto: on land")])
        self.assertIn("auto trimmed", said[-1])
        n = len(said)
        run_edits.app_trim({"trim": {"rider": "dustin", "run": "x'; drop table dws; --", "action": "undo"}}, said.append)
        self.assertEqual(len(said), n)


    def test_from_the_site_sets_the_ends(self):
        """dwp/api/trim set (#112): the kept part's ends, epoch seconds."""
        self.sql(f"insert into dwlist (id, rider) values ('{RUN}', 'dustin');")
        said = []
        def ask(start, end, rider="dustin"):
            run_edits.app_trim({"trim": {"rider": rider, "run": RUN, "action": "set",
                                         "start": T0 + start, "end": T0 + end}}, said.append)
        ask(40, 150, rider="walter")
        self.assertEqual(self.trims(), [(30, None, "auto: on land")])
        ask(40, 150)
        self.assertEqual(self.trims(), [(40, 150, "site trim by dustin")])
        self.assertIn("trimmed a run to", said[-1])
        ask(0, 190)  # the track's own ends: no trim there
        self.assertEqual(self.trims(), [(None, None, "site trim by dustin")])
        ask(100, 130)  # under a minute
        self.assertEqual(self.trims(), [(None, None, "site trim by dustin")])
        self.assertIn("too little", said[-1])


class AppGlitchTest(EditTest):
    def setUp(self):
        super().setUp()
        speeds = [20, 40, 45, 48, 42, 25, 24]  # no lone spikes
        pts = ",".join(f"(to_timestamp({T0 + i}), {T0 + i}, {v}, '{RUN}')" for i, v in enumerate(speeds))
        self.sql(f"insert into dws (ts, tsi, speed, dwid) values {pts};"
                 f"insert into dwlist (id, rider, max_speed_kmh) values ('{RUN}', 'dustin', 48);")

    def top(self):
        return self.query(f"select max_speed_kmh as v from dwlist where id = '{RUN}'")[0]["v"]

    def test_drop_and_restore_from_the_site(self):
        """dwp/api/glitch (#112): drop the reading the site showed, put them all back."""
        said = []
        def ask(action, rider="dustin", **kw):
            run_edits.app_glitch({"glitch": {"rider": rider, "run": RUN, "action": action, **kw}}, said.append)
        ask("drop", rider="walter", at=T0 + 3)
        self.assertEqual(self.top(), 48)
        self.assertIn("isn't theirs", said[-1])
        ask("drop", at=T0 + 3)
        self.assertEqual(self.top(), 45)
        self.assertIn("48.0 → 45.0", said[-1])
        ask("drop", at=T0 + 3)  # again: already dropped, nothing changes
        self.assertEqual(self.top(), 45)
        ask("restore")
        self.assertEqual(self.top(), 48)
        n = len(said)
        ask("drop")  # no time
        self.assertEqual(len(said), n)


class AppSplitTest(EditTest):
    def setUp(self):
        super().setUp()
        # 30 points 10 s apart, trimmed to T0+20..T0+270, a speed exclusion late on
        pts = ",".join(f"(to_timestamp({T0 + 10 * i}), {T0 + 10 * i}, 20, '{RUN}')" for i in range(30))
        self.sql(f"insert into dws (ts, tsi, speed, dwid) values {pts};"
                 f"insert into dwlist (id, rider) values ('{RUN}', 'dustin');"
                 f"insert into run_gear values ('{RUN}', '{GATOR}');"
                 f"insert into speed_exclusions select dwid, ts, speed, 'x', now() from dws where tsi = {T0 + 250};"
                 f"insert into run_trims values ('{RUN}', to_timestamp({T0 + 20}), to_timestamp({T0 + 270}), 'auto: on land', now());")
        self.restat = []
        def db_change(what, dwid, change, dwids, auto_trim=False):
            self.restat.append(sorted(dwids))
            return self.cli(["-c", change])
        self.patches.append(p := mock.patch.object(run_edits, "db_change", db_change))
        p.start()

    def runs(self):
        return [(r["id"], r["n"], r["s"], r["e"], r["g"], r["x"]) for r in self.query(
            f"select l.id::varchar as id, (select count(*) from dws where dwid = l.id) as n, "
            f"(select epoch(start_ts) - {T0} from run_trims where dwid = l.id) as s, "
            f"(select epoch(end_ts) - {T0} from run_trims where dwid = l.id) as e, "
            "(select count(*) from run_gear where dwid = l.id) as g, "
            "(select count(*) from speed_exclusions where dwid = l.id) as x "
            "from dwlist l order by (select min(ts) from dws where dwid = l.id)")]

    def test_split_and_join_from_the_site(self):
        """dwp/api/split (#148): split where the site says, join the first part back up."""
        said = []
        def ask(action, rider="dustin", run=RUN, **kw):
            run_edits.app_split({"split": {"rider": rider, "run": run, "action": action, **kw}}, said.append)
        ask("split", rider="walter", at=T0 + 150)
        self.assertIn("isn't theirs", said[-1])
        ask("split", at=T0 + 40)  # within a minute of the kept start
        self.assertIn("isn't within the run", said[-1])
        self.assertEqual(len(self.runs()), 1)
        ask("split", at=T0 + 150)
        runs = self.runs()
        self.assertEqual(len(runs), 2)
        new = runs[1][0]
        self.assertEqual(runs, [(RUN, 15, 20, None, 1, 0), (new, 15, None, 270, 1, 1)])
        self.assertEqual(self.restat[-1], sorted([RUN, new]))
        self.assertIn(f"run.html?id={new}", said[-1])
        ask("join", run=new)  # the second part: nothing starts where it ends
        self.assertIn("no run of theirs starts right where it ends", said[-1])
        ask("join")
        self.assertEqual(self.runs(), [(RUN, 30, 20, 270, 1, 1)])
        self.assertIn("joined a run back up", said[-1])
        reason = self.query(f"select reason from run_trims where dwid = '{RUN}'")[0]["reason"]
        self.assertEqual(reason, "site join by dustin")
        n = len(said)
        ask("split")  # no time
        ask("split", run="x'; drop table dws; --", at=T0 + 150)
        self.assertEqual(len(said), n)


class AppGearTest(EditTest):
    def gear(self):
        return [(r["kind"], r["name"]) for r in self.query(
            f'select g.kind, g."name" from run_gear rg join gear g on g.id = rg.gear_id where rg.dwid = \'{RUN}\' order by g.kind')]

    def test_from_the_site_only_on_the_riders_own_run(self):
        """dwp/api/run-gear (#97): matched as !gear matches, on the rider's own run."""
        self.sql(f"insert into dwlist (id, rider) values ('{RUN}', 'dustin');")
        said = []
        def ask(rider, kind, name, run=RUN):
            run_edits.app_gear({"gear": {"rider": rider, "run": run, "kind": kind, "name": name}}, said.append)
        ask("walter", "board", "gator")
        self.assertEqual(self.gear(), [])
        self.assertIn("isn't theirs", said[-1])
        ask("dustin", "board", "gator")
        self.assertEqual(self.gear(), [("board", "Kalama Gator 105L")])
        self.assertIn("set a run's board to Kalama Gator 105L", said[-1])
        ask("dustin", "foil", "orca")
        self.assertIn("didn't match", said[-1])
        ask("dustin", "foil", "new Axis Spitfire 1180")
        self.assertEqual(self.gear(), [("board", "Kalama Gator 105L"), ("foil", "Axis Spitfire 1180")])
        ask("dustin", "board", "unspecified")
        self.assertEqual(self.gear(), [("foil", "Axis Spitfire 1180")])
        ask("dustin", "hat", "straw")
        self.assertIn("isn't a gear kind", said[-1])
        n = len(said)
        ask("dustin", "board", "gator", run="x'; drop table dws; --")
        self.assertEqual(len(said), n)

    def test_activity_and_downwind_from_the_app(self):
        """The apps' Edit run sheet sets the activity and downwind on run-gear too."""
        self.sql(f"insert into dwlist (id, rider, activity, downwind) values ('{RUN}', 'dustin', 'sup_foil', true);")
        said = []
        def ask(rider, kind, name):
            run_edits.app_gear({"gear": {"rider": rider, "run": RUN, "kind": kind, "name": name}}, said.append)
        def row():
            r = self.query(f"select activity, downwind from dwlist where id = '{RUN}'")[0]
            return r["activity"], r["downwind"]
        ask("walter", "activity", "wing")
        self.assertEqual(row(), ("sup_foil", True))
        ask("dustin", "activity", "Wing")
        self.assertEqual(row(), ("wing", True))
        ask("dustin", "activity", "hat")
        self.assertIn("no activity 'hat'", said[-1])
        self.assertEqual(row(), ("wing", True))
        ask("dustin", "downwind", "false")
        self.assertEqual(row(), ("wing", False))
        ask("dustin", "downwind", "maybe")
        self.assertIn("true or false", said[-1])
        self.assertEqual(row(), ("wing", False))


class WhereFromTest(unittest.TestCase):
    def test_says_what_asked(self):
        """The admin room's line says the site, the app or the command line."""
        import app_people
        devices = {"devices": [{"device": "b", "kind": "browser"}, {"device": "a", "kind": None},
                               {"device": "c", "kind": "cli"}]}
        with mock.patch.object(app_people, "_call", return_value=devices):
            self.assertEqual(run_edits.where_from("b"), " from the site")
            self.assertEqual(run_edits.where_from("a"), " from the app")
            self.assertEqual(run_edits.where_from("c"), " from the command line")
            self.assertEqual(run_edits.where_from("z"), "")
            self.assertEqual(run_edits.where_from(None), "")
        with mock.patch.object(app_people, "_call", side_effect=app_people.Trouble("no token")):
            self.assertEqual(run_edits.where_from("b"), "")


if __name__ == "__main__":
    unittest.main()


class AppGearEditTest(EditTest):
    def gear(self, rider="dustin"):
        return [(r["kind"], r["name"], r["retired"]) for r in self.query(
            f'select kind, "name", coalesce(retired, false) as retired from gear '
            f"where rider = '{rider}' order by kind, \"name\"")]

    def acts(self, name):
        return [r["activity"] for r in self.query(
            "select ga.activity from gear_activities ga join gear g on g.id = ga.gear_id "
            f"where g.\"name\" = '{name}' order by ga.activity")]

    def test_add_rename_retire_and_activities_from_the_app(self):
        """dwp/api/gear (#107): only the rider's own gear; made if new."""
        said = []
        def ask(**g):
            run_edits.app_gear_edit({"gear": {"rider": "dustin", "kind": "foil", **g}}, said.append)
        ask(name="Axis Spitfire 1180", activities=["sup_foil"])
        self.assertIn(("foil", "Axis Spitfire 1180", False), self.gear())
        self.assertEqual(self.acts("Axis Spitfire 1180"), ["sup_foil"])
        self.assertIn("added Axis Spitfire 1180", said[-1])
        ask(name="axis spitfire 1180", to="Axis Spitfire 1180 v2", retired=True, activities=[])
        self.assertIn(("foil", "Axis Spitfire 1180 v2", True), self.gear())
        self.assertNotIn(("foil", "Axis Spitfire 1180", False), self.gear())
        self.assertEqual(self.acts("Axis Spitfire 1180 v2"), [])
        n = len(said)
        ask(name="Axis Spitfire 1180 v2", retired=True)  # nothing to change: nothing done, nothing said
        self.assertEqual(len(said), n)
        ask(name="Axis Spitfire 1180 v2", activities=["skydiving"])
        self.assertIn("no activity skydiving", said[-1])
        run_edits.app_gear_edit({"gear": {"rider": "dustin", "kind": "board", "name": "Kalama Gator 105L",
                                          "to": "Gator"}}, said.append)
        # walter's Gator is his, so dustin may take the name
        self.assertIn(("board", "Gator", False), self.gear())
        self.assertEqual(self.gear("walter"), [("board", "Gator", False)])
        run_edits.app_gear_edit({"gear": {"rider": "dustin", "kind": "board", "name": "new one", "to": "Gator"}},
                                said.append)
        self.assertIn("already have", said[-1])
        run_edits.app_gear_edit({"gear": {"rider": "dustin", "kind": "hat", "name": "straw"}}, said.append)
        self.assertIn("isn't a gear kind", said[-1])
        n = len(said)
        ask(name="x" * 81)
        ask(name="Axis", retired="yes")
        self.assertEqual(len(said), n)
