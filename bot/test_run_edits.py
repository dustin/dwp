"""The bot's run edits against a scratch database made from db/schema.sql:
!gearfor (dwp #117) and !trim undo of an auto trim (#137). Needs the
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
        pts = ",".join(f"(to_timestamp({T0 + 10 * i}), 20.9, -156.4, '{RUN}')" for i in range(20))
        self.sql(f"insert into dws (ts, lat, lon, dwid) values {pts};"
                 f"insert into run_trims values ('{RUN}', to_timestamp({T0 + 30}), null, 'auto: on land', now());")
        for name in ("latest", "summary"):
            p = mock.patch.object(run_edits, name, return_value=({} if name == "latest" else ("", "")))
            p.start()
            self.patches.append(p)
        # db_change without the stats (they need the beaches): just the change
        self.patches.append(p := mock.patch.object(
            run_edits, "db_change", lambda what, dwid, change, dwids: self.cli(["-c", change])))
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

    def test_trim_again_after_undo(self):
        run_edits.trim(self.mx, "!room", "$e", RUN, "dustin", "@d:x", undo=True)
        run_edits.trim(self.mx, "!room", "$e", RUN, "dustin", "@d:x", end="1m")
        self.assertEqual(self.trims(), [(None, 130, "!trim by @d:x")])


if __name__ == "__main__":
    unittest.main()
