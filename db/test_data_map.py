"""Every table dwp-api keeps reaches the dwp database or is a named
exception (dwp #186, the data map of #179). A new table in
api/src/Store/Schema.hs fails this until it's synced (GET /backend/sync,
or Store/Dump.hs and run-events-sync's TABLES) or listed below with why."""

import importlib.machinery
import importlib.util
import os
import re
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
API = os.path.join(os.path.dirname(HERE), "api", "src", "Store")

# Paged by GET /backend/sync itself (Store/SQLite.hs Sync).
SYNC_PAGE = {"events", "devices", "workout_health", "edits", "crews", "crew_members"}

# dwp-api tables that stay out of the database, and why.
EXCEPTIONS = {
    "mqtt_outbox": "a queue: messages held until the broker acks them",
    "bot_requests": "a queue: trims, gear, glitches, splits until dwp-importer has done them; what they change is in the database",
    "synced": "the sync's own bookkeeping: how far the database has each table",
    "live_bans": "moderation state that lasts hours at most (!ban): who can't share live until when; no rider data",
    "push_switch": "an admin's switch (!push off): whether notifications go out right now; no rider data",
    "admins": "a copy: admin_log (synced) has every change to it, and the database's app_admins view works it out",
    "motion_switch": "an admin's switch (!motion): who may send watch motion captures; every change is in admin_log (synced)",
    "motion_captures": "staging: a watch motion capture waits here only until db/motion-sync moves it into motion_captures and motion_samples",
    "motion_parts": "staging: the parts of a capture in motion_captures, dropped with it",
}


def api_tables():
    with open(os.path.join(API, "Schema.hs")) as f:
        return set(re.findall(r'CREATE TABLE IF NOT EXISTS (\w+)\(', f.read()))


def dumped():
    with open(os.path.join(API, "Dump.hs")) as f:
        return set(re.findall(r'^  "(\w+)" -> Just', f.read(), re.M))


def synced_by_script():
    loader = importlib.machinery.SourceFileLoader("res_map", os.path.join(HERE, "run-events-sync"))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return {t[0] for t in mod.TABLES}


class DataMapTest(unittest.TestCase):
    def test_every_table_is_synced_or_excepted(self):
        tables = api_tables()
        self.assertIn("events", tables)  # the parse found them
        left = tables - SYNC_PAGE - dumped() - set(EXCEPTIONS)
        self.assertEqual(left, set(), "dwp-api tables neither synced nor listed as exceptions")

    def test_the_sync_copies_what_dwp_api_serves(self):
        self.assertEqual(synced_by_script(), dumped())

    def test_no_stale_names(self):
        tables = api_tables()
        self.assertEqual((SYNC_PAGE | dumped() | set(EXCEPTIONS)) - tables, set())


if __name__ == "__main__":
    unittest.main()
