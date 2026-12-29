"""db/replicate (dwp #229).

The passes run against two local DuckDB files: each side is a directory
holding a quack-init.sql, as the real ones are, only attaching a local file
instead of a quack URI, and replica_attach is replaced with one for that (the
real one keeps refusing anything but quack). What's locked in is what 2faf626
changed and nothing checked: rows are bucketed by a key that keeps a write's
rows together (the run, else the day, else the row) so an import changes a
bucket or two instead of all of dws; remembered buckets carry their key, so
state from before it is hashed again rather than trusted with the wrong one;
and the replace threshold counts rows, not buckets.

The SQL a quack server is sent can't be run from here, so QuackSqlTest checks
what copy_rows builds for it -- the catalog under the attach, the INSTALL and
LOAD, the token, and that a failure doesn't leak it -- and that an init which
isn't quack is still refused. ViewCompareTest covers the one comparison a
view's DDL goes through.

    python3 -m unittest db/test_replicate.py

The passes need the duckdb CLI (2.0) on PATH, as db's nix shell has it; the
other two need nothing and never skip.
"""

import importlib.machinery
import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
SCHEMA = open(os.path.join(HERE, "schema.sql")).read()

# What quack-server.nix renders into a side's quack-init.sql: the side is a
# quack URI, attached under an alias and connected to, and its catalog is
# whatever the init USEs.
QUACK_INIT = """ATTACH 'quack:127.0.0.1:9495' AS studio (TOKEN 'sekret');
CONNECT studio;
USE dwp;
"""

# 12 runs of 2000 points: dws is 24000 rows, which is 8 buckets of some
# 3000, so a run imported or deleted is a bucket or two out of eight rather
# than the whole table -- enough for a pass to have a choice to make.
RUNS = 12
POINTS = 2000
T0 = 1797377400     # 2026-12-15 13:30 HST


def run_uuid(r):
    """Run r's dwid."""
    return f"{r:08x}-0000-0000-0000-000000000000"


def points(r, n=POINTS, step=10):
    """n trackpoints for run r, seconds step apart from T0."""
    return f"""
insert into dws (tsi, ts, date, "time", lat, lon, speed, heading, hr, distance, dwid)
select i * 10.0,
       to_timestamp({T0} + i * {step}),
       date '2026-12-15',
       time '06:00:00',
       20.9 + (i % 100) / 10000.0,
       -156.4 + (i % 100) / 10000.0,
       3.0 + (i % 7) / 10.0,
       (i % 36) * 10.0,
       100 + (i % 60),
       i * 10.0 / 1000.0,
       '{run_uuid(r)}'::uuid
  from generate_series(1, {n}) g(i);
"""


SEED = "\n".join(points(r) for r in range(1, RUNS + 1)) + """
-- wind has no dwid: its rows are bucketed by the day of their ts.
insert into wind (site, ts, day, wavg, wdir, wgust, wlull)
select 'kihei', to_timestamp(1797377400 + i * 3600), date '2026-12-15',
       12.0, 90.0, 18.0, 8.0
  from generate_series(1, 10) g(i);
-- riders has neither a dwid nor a date: its rows are bucketed whole.
insert into riders (rider, "name", hub)
select 'r' || i, 'Rider ' || i, i % 2 = 0 from generate_series(1, 3) g(i);
"""


def load():
    """db/replicate, which reads DWP_DB, DWP_REPLICA and DWP_REPLICATE_STATE
    as it's loaded: set them first."""
    loader = importlib.machinery.SourceFileLoader("replicate", os.path.join(HERE, "replicate"))
    m = importlib.util.module_from_spec(importlib.util.spec_from_loader("replicate", loader))
    loader.exec_module(m)
    return m


def run_sql(db, sql):
    """sql on a side's own file, as an import or a delete would."""
    r = subprocess.run(["duckdb", db, "-bail"], input=sql, capture_output=True, text=True)
    if r.returncode != 0 or "Error" in r.stderr:
        raise RuntimeError(r.stderr)


class QuackSqlTest(unittest.TestCase):
    """The SQL db/replicate sends a quack server. No server here to send it
    to, so run() is stubbed and what it was handed is checked."""

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.src = os.path.join(self.dir.name, "src")
        self.rep = os.path.join(self.dir.name, "rep")
        for side in (self.src, self.rep):
            os.mkdir(side)
            with open(os.path.join(side, "quack-init.sql"), "w") as f:
                f.write(QUACK_INIT)
        patch = mock.patch.dict(os.environ, {"DWP_DB": self.src, "DWP_REPLICA": self.rep})
        patch.start()
        self.addCleanup(patch.stop)
        self.R = load()
        self.sent = []
        self.R.run = lambda where, sql, rows=False: self.sent.append((where, sql))

    def test_the_init_gives_the_uri_token_and_catalog(self):
        a = self.R.replica_attach()
        self.assertEqual((a.uri, a.token, a.cat), ("quack:127.0.0.1:9495", "sekret", "dwp"))

    def test_an_init_that_isnt_quack_is_refused(self):
        # A side reached any other way is not a side db/replicate can push
        # to: taking the first ATTACH of any kind would have the other
        # server attach -- and fill -- whatever path that read as.
        for init in ("ATTACH IF NOT EXISTS 'quack:127.0.0.1:9495' AS s (TOKEN 't');\nUSE dwp;\n",
                     "ATTACH DATABASE '/x.duckdb' AS s;\nUSE s;\n",
                     "ATTACH '/x.duckdb';\nUSE x;\n",
                     "USE memory;\n"):
            with open(os.path.join(self.rep, "quack-init.sql"), "w") as f:
                f.write(init)
            with self.assertRaises(self.R.Failed, msg=init):
                self.R.replica_attach()

    def test_push_writes_through_the_attach(self):
        self.R.copy_rows("dws")
        where, sql = self.sent[-1]
        self.assertEqual(where, self.R.SRC, "this side's server does the writing")
        self.assertIn("INSTALL quack; LOAD quack;", sql)
        self.assertIn("ATTACH 'quack:127.0.0.1:9495' AS dwp_replica (TOKEN 'sekret');", sql)
        self.assertIn('INSERT INTO dwp_replica."dwp".main."dws" SELECT * FROM main."dws" x ;', sql)
        self.assertIn("DETACH dwp_replica;", sql)

    def test_push_of_some_rows_says_which(self):
        self.R.copy_rows("dws", "where (k)::bigint in (1, 2)")
        self.assertIn('INSERT INTO dwp_replica."dwp".main."dws" '
                      'SELECT * FROM main."dws" x where (k)::bigint in (1, 2);',
                      self.sent[-1][1])

    def test_pull_reads_through_the_attach(self):
        self.R.PULL[0] = True  # load() gives every test its own module
        self.R.copy_rows("dws")
        where, sql = self.sent[-1]
        self.assertEqual(where, self.R.REP, "the replica's side does the reading")
        self.assertIn("INSTALL quack; LOAD quack;", sql)
        self.assertIn("ATTACH 'quack:127.0.0.1:9495' AS dwp_replica_src (TOKEN 'sekret');", sql)
        self.assertIn('INSERT INTO main."dws" '
                      'SELECT * FROM dwp_replica_src."dwp".main."dws" x ;', sql)

    def test_a_failure_does_not_leak_the_token(self):
        # run() puts the SQL it was given into the failure it raises, and the
        # SQL's ATTACH line carries the token, so that is what leaks.
        def refuse(where, sql, rows=False):
            raise self.R.Failed(sql)

        self.R.run = refuse
        with self.assertRaises(self.R.Failed) as e:
            self.R.copy_rows("dws")
        self.assertNotIn("sekret", str(e.exception))
        self.assertIn("<token>", str(e.exception))


class ViewCompareTest(unittest.TestCase):
    """schema() decides a view is changed by comparing its DDL."""

    def setUp(self):
        self.R = load()

    def test_an_exclude_list_in_a_new_order_is_the_same_view(self):
        # DuckDB doesn't keep the order of an EXCLUDE list across writes:
        # after one, run_points' comes back with them swapped, which reads
        # as a schema change and would remake the view every pass.
        self.assertTrue(self.R.same_view(
            'CREATE VIEW v AS SELECT * EXCLUDE ("source", added_at) FROM t;',
            'CREATE VIEW v AS SELECT * EXCLUDE (added_at, "source") FROM t;'))

    def test_a_view_that_really_changed_is_not(self):
        self.assertFalse(self.R.same_view(
            'CREATE VIEW v AS SELECT * EXCLUDE ("source") FROM t;',
            'CREATE VIEW v AS SELECT * EXCLUDE (added_at) FROM t;'))
        self.assertFalse(self.R.same_view(
            'CREATE VIEW v AS SELECT * EXCLUDE ("source", added_at) FROM t;',
            'CREATE VIEW v AS SELECT * EXCLUDE ("source", added_at) FROM u;'))

    def test_a_view_the_replica_lacks_is_not(self):
        self.assertFalse(self.R.same_view(None, 'CREATE VIEW v AS SELECT 1;'))


@unittest.skipUnless(shutil.which("duckdb"), "no duckdb CLI")
class ReplicateTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # The schema and its 24000 points are the same for every test; build
        # them once and copy the pair into each test's own directory.
        cls.dir = tempfile.TemporaryDirectory()
        cls.seed = {n: cls.side(os.path.join(cls.dir.name, n), seeded)
                    for n, seeded in (("src", True), ("rep", False))}

    @classmethod
    def tearDownClass(cls):
        cls.dir.cleanup()

    @staticmethod
    def side(root, seeded):
        """A side directory under root holding a local DuckDB file, and an
        init attaching it."""
        os.mkdir(root)
        db = os.path.join(root, "db.duckdb")
        with open(os.path.join(root, "quack-init.sql"), "w") as f:
            f.write(f"ATTACH '{db}' AS dwp;\nUSE dwp;\n")
        run_sql(db, SCHEMA + (SEED if seeded else ""))
        return db

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        # Each side is copied where it stands and given its own init: the
        # init names the file by absolute path, so a copy's has to name the
        # copy.
        self.src, self.rep = (self.copy_side(n) for n in ("src", "rep"))
        self.state = os.path.join(self.dir.name, "state.json")
        patch = mock.patch.dict(os.environ, {"DWP_DB": self.src, "DWP_REPLICA": self.rep,
                                             "DWP_REPLICATE_STATE": self.state})
        patch.start()
        self.addCleanup(patch.stop)
        self.R = load()
        # Both sides are local files here, so there is no quack to attach:
        # replica_attach says so, and copy_rows builds the SQL for it.
        self.R.replica_attach = self.local_attach

    def local_attach(self, where=None):
        """db/replicate's replica_attach for sides that are local files: the
        file to attach, no catalog under it, nothing to install."""
        return self.R.Attach(os.path.join(where or self.rep, "db.duckdb"), None, None, "")

    def copy_side(self, name):
        """name's side, copied into this test's directory and attached from
        there: the directory db/replicate runs duckdb in."""
        where = os.path.join(self.dir.name, name)
        os.mkdir(where)
        db = os.path.join(where, "db.duckdb")
        shutil.copyfile(self.seed[name], db)
        with open(os.path.join(where, "quack-init.sql"), "w") as f:
            f.write(f"ATTACH '{db}' AS dwp;\nUSE dwp;\n")
        return where

    def q(self, side, sql):
        run_sql(os.path.join(side, "db.duckdb"), sql)

    def rows(self, side, sql):
        """sql on a side, through db/replicate's own run()."""
        return self.R.run(side, sql, rows=True)

    def by_run(self, side):
        return {r["dwid"]: r["n"] for r in self.rows(
            side, "select dwid::varchar as dwid, count(*) as n from main.dws group by all;")}

    def record(self, name):
        """Call name on db/replicate through, recording its arguments: what
        it was asked to copy, or which side it hashed."""
        calls = []
        real = getattr(self.R, name)

        def wrapped(*a, **k):
            calls.append(a)
            return real(*a, **k)

        setattr(self.R, name, wrapped)
        return calls

    @staticmethod
    def dws(calls):
        """The dws rows record("copy_rows") saw as (table, the rows' where)."""
        return [(a[0], a[1] if len(a) > 1 else "") for a in calls if a[0] == "dws"]

    def test_an_import_changes_only_the_buckets_it_touches(self):
        copies = self.record("copy_rows")
        self.assertEqual(self.R.sync(), 0)
        self.assertEqual(self.dws(copies), [("dws", "")],
                         "the first pass has nothing to go by: it copies all of dws")
        self.q(self.src, points(RUNS + 1, 500))
        del copies[:]
        self.assertEqual(self.R.sync(), 0)
        # One run imported: the one bucket its dwid falls in, not every one.
        # This is what 2faf626 changed -- before it the rows were bucketed
        # by a hash of the row, so one run's points landed in nearly every
        # bucket and the pass replaced all of dws.
        self.assertEqual(len(self.dws(copies)), 1, f"one run imported, but {copies}")
        _, where = self.dws(copies)[0]
        self.assertTrue(where.startswith("where "), f"not a bucket: {where!r}")
        self.assertEqual(where.count(" in ("), 1, f"not one bucket: {where!r}")
        self.assertNotIn(",", where.split(" in (", 1)[1], f"more than one bucket: {where!r}")
        self.assertEqual(self.by_run(self.rep), self.by_run(self.src))

    def test_a_deleted_run_goes_from_the_replica(self):
        self.R.sync()
        self.q(self.src, f"delete from dws where dwid = '{run_uuid(2)}'::uuid;")
        self.assertEqual(self.R.sync(), 0)
        self.assertNotIn(run_uuid(2), self.by_run(self.rep))
        self.assertEqual(self.by_run(self.rep), self.by_run(self.src))

    def test_a_changed_table_is_made_again(self):
        self.R.sync()
        self.q(self.src, "alter table dws add column note varchar;")
        self.assertEqual(self.R.sync(), 0)
        self.assertEqual(self.R.catalog(self.R.REP)["table"]["dws"],
                         self.R.catalog(self.R.SRC)["table"]["dws"])
        self.assertEqual(self.by_run(self.rep), self.by_run(self.src))

    def test_state_from_before_the_key_is_hashed_again(self):
        self.R.sync()
        self.q(self.src, points(RUNS + 1, 500))
        self.R.sync()  # now the buckets are remembered, with their key
        with open(self.state) as f:
            st = json.load(f)
        # What 2faf626 found: buckets remembered with no key of their own.
        st["buckets"] = {t: {"n": v["n"], "b": v["b"]} for t, v in st["buckets"].items()}
        with open(self.state, "w") as f:
            json.dump(st, f)
        hashed = self.record("buckets")
        self.q(self.src, points(RUNS + 2, 500))
        self.assertEqual(self.R.sync(), 0)
        self.assertIn(self.R.REP, [c[0] for c in hashed if c[1] == "dws"],
                      "remembered buckets with no key: hash the replica's again")
        del hashed[:]
        self.q(self.src, points(RUNS + 3, 500))
        self.assertEqual(self.R.sync(), 0)
        self.assertNotIn(self.R.REP, [c[0] for c in hashed if c[1] == "dws"],
                         "and now the key is remembered: don't hash it again")

    def test_most_rows_differing_replaces_the_table(self):
        self.R.sync()
        # Nearly every run gone: the replica holds rows the database no
        # longer has in most of the table, so it is replaced whole rather
        # than patched a bucket at a time (an import of one run is the other
        # half of this, in test_an_import_changes_only_the_buckets_it_touches).
        self.q(self.src, f"delete from dws where dwid <> '{run_uuid(1)}'::uuid;")
        copies = self.record("copy_rows")
        self.assertEqual(self.R.sync(), 0)
        self.assertEqual(self.dws(copies), [("dws", "")])
        self.assertEqual(self.by_run(self.rep), self.by_run(self.src))

    def test_pull_fills_the_replica_from_the_database(self):
        # --pull: the replica's side's server reads the database's side, for
        # a host filling itself (dwp-failover).
        self.R.PULL[0] = True  # load() gives every test its own module
        ran = self.record("run")
        self.assertEqual(self.R.sync(), 0)
        self.assertEqual(self.by_run(self.rep), self.by_run(self.src))
        # Every read went to the replica's side, which attached the
        # database's; none went to the database's side to write.
        sides = {c[0] for c in ran if "INSERT INTO" in c[1]}
        self.assertEqual(sides, {self.R.REP}, f"the reading side: {sides}")

    def test_check_says_what_differs(self):
        self.R.sync()
        self.assertEqual(self.R.main(["--check"]), 0)
        self.q(self.src, points(RUNS + 1, 500))
        self.assertEqual(self.R.main(["--check"]), 1)

    def test_each_table_buckets_by_what_its_rows_share(self):
        keys = self.R.bucket_keys(self.R.SRC, {"dws", "wind", "riders"})
        self.assertEqual(keys["dws"], "md5_number_lower(coalesce(x.dwid::varchar, ''))")
        self.assertIn('x."ts"::date', keys["wind"])
        self.assertEqual(keys["riders"], self.R.RH)


if __name__ == "__main__":
    unittest.main()