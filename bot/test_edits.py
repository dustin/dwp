"""Queued from/to edits (dwp #175, edits.py) against the scratch database
test_run_edits.py makes from db/schema.sql. Needs the duckdb CLI.

    cd bot && python3 -m unittest test_edits.py
"""

import json
import os
from pathlib import Path
import shutil
import sys
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import edits  # noqa: E402
import dwp_publish  # noqa: E402
from test_run_edits import AUTO_TRIM, GATOR, RUN, T0, EditTest  # noqa: E402

OTHER = "00000000-0000-0000-0000-000000000002"


@unittest.skipUnless(shutil.which("duckdb"), "no duckdb CLI")
class SettleTest(EditTest):
    def setUp(self):
        super().setUp()
        # 30 points 10 s apart, 3 on land at the start; speeds with a spike at T0+150
        pts = ",".join(
            f"(to_timestamp({T0 + 10 * i}), {T0 + 10 * i}, {60 if i == 15 else 20}, "
            f"{20.9 + (0 if i < 3 else 0.01)}, -156.4, 20.9, -156.4, '{RUN}')" for i in range(30))
        self.sql(f"insert into dws (ts, tsi, speed, lat, lon, nearest_land_lat, nearest_land_lon, dwid) values {pts};"
                 f"insert into dwlist (id, rider, activity, downwind, max_speed_kmh) "
                 f"values ('{RUN}', 'dustin', 'sup_foil', true, 60);"
                 f"insert into run_gear values ('{RUN}', '{GATOR}');")

        def stats(dwids, auto_trim):
            ids = ", ".join(f"('{d}'::uuid)" for d in dwids)
            return (f"create or replace temp table restat as select * from (values {ids}) v(dwid);\n"
                    + (AUTO_TRIM if auto_trim else ""))
        self.patches.append(p := mock.patch.object(dwp_publish, "run_stats_sql", stats))
        p.start()

    def edit(self, field, frm, to, rider="dustin", run=RUN):
        return edits.settle({"id": "e1", "rider": rider, "run": run, "field": field, "from": frm, "to": to})

    def row(self):
        return self.query(f"select activity, downwind, max_speed_kmh as top from dwlist where id = '{RUN}'")[0]

    def test_a_value_from_to(self):
        self.assertEqual(self.edit("activity", "sup_foil", "wing"), {"state": "applied"})
        self.assertEqual(self.row()["activity"], "wing")
        # the same edit again, or another device asking the same: nothing to do
        self.assertEqual(self.edit("activity", "sup_foil", "Wing"), {"state": "same"})
        # one made before the change landed, to something else: a conflict, left alone
        self.assertEqual(self.edit("activity", "sup_foil", "prone"), {"state": "conflict", "current": "wing"})
        self.assertEqual(self.row()["activity"], "wing")
        self.assertEqual(self.edit("activity", "wing", "skydiving")["state"], "refused")
        self.assertEqual(self.edit("downwind", True, False), {"state": "applied"})
        self.assertFalse(self.row()["downwind"])
        self.assertEqual(self.edit("downwind", True, "no")["state"], "conflict")
        self.assertEqual(self.edit("downwind", False, "no")["state"], "refused")

    def test_only_the_riders_own_run(self):
        out = self.edit("activity", "sup_foil", "wing", rider="walter")
        self.assertEqual(out["state"], "refused")
        self.assertEqual(self.row()["activity"], "sup_foil")
        self.assertEqual(self.edit("activity", "sup_foil", "wing", run="x'; drop table dws; --")["state"], "refused")
        self.assertEqual(self.edit("nope", None, 1)["state"], "refused")

    def test_gear_on_a_run(self):
        self.assertEqual(self.edit("gear:board", "kalama gator 105l", None), {"state": "applied"})
        self.assertEqual(self.edit("gear:board", None, "KALAMA GATOR 105L"), {"state": "applied"})
        # their own Gator, as they wrote it, not a second one
        self.assertEqual(self.query("select count(*) as n from gear where rider = 'dustin'")[0]["n"], 1)
        self.assertEqual(self.edit("gear:foil", None, "Axis Spitfire 1180"), {"state": "applied"})
        self.assertEqual(self.edit("gear:foil", None, "Axis Spitfire 1180"), {"state": "same"})
        self.assertEqual(self.edit("gear:foil", None, "Orca 685"), {"state": "conflict", "current": "Axis Spitfire 1180"})
        self.assertEqual(self.edit("gear:hat", None, "straw")["state"], "refused")
        # a wing, which the published files don't carry: no from, so whatever it was
        out = edits.settle({"id": "e", "rider": "dustin", "run": RUN, "field": "gear:foil", "to": "Orca 685"})
        self.assertEqual(out, {"state": "applied"})

    def test_trim(self):
        none = {"start": None, "end": None}
        self.assertEqual(self.edit("trim", None, {"start": T0 + 20, "end": None}), {"state": "applied"})
        self.assertEqual(self.edit("trim", none, {"start": T0 + 20, "end": None}), {"state": "same"})
        self.assertEqual(self.edit("trim", none, {"start": T0 + 40, "end": None}),
                         {"state": "conflict", "current": {"start": T0 + 20, "end": None}})
        self.assertEqual(self.edit("trim", {"start": T0 + 20, "end": None}, None), {"state": "applied"})
        # undone: a row that trims nothing, so auto trim leaves it alone
        self.assertEqual(self.query(f"select start_ts, end_ts from run_trims where dwid = '{RUN}'"),
                         [{"start_ts": None, "end_ts": None}])
        self.assertEqual(self.edit("trim", None, "auto"), {"state": "applied"})
        self.assertEqual(self.query(f"select epoch(start_ts) - {T0} as s from run_trims where dwid = '{RUN}'"), [{"s": 30}])
        self.assertEqual(self.edit("trim", {"start": T0 + 30, "end": None}, "auto"), {"state": "same"})
        self.assertEqual(self.edit("trim", None, {"start": T0, "end": T0 + 30})["state"], "refused")

    def test_glitch(self):
        self.sql(f"insert into dwlist (id, rider) values ('{OTHER}', 'dustin');")
        self.assertEqual(self.edit(f"glitch:{T0 + 150}", False, True), {"state": "applied"})
        self.assertEqual(self.row()["top"], 20)
        self.assertEqual(self.edit(f"glitch:{T0 + 150}", False, True), {"state": "same"})
        # put back, then a late drop of it from another device: no longer what it saw
        self.assertEqual(self.edit(f"glitch:{T0 + 150}", True, False), {"state": "applied"})
        self.assertEqual(self.row()["top"], 60)
        self.assertEqual(self.edit(f"glitch:{T0 + 150}", True, False), {"state": "same"})
        self.assertEqual(self.edit(f"glitch:{T0 + 151.5}", False, True)["state"], "refused")

    def test_split_and_join(self):
        to = {"at": T0 + 150, "run": OTHER}
        self.assertEqual(self.edit("split", None, to), {"state": "applied"})
        n = lambda d: self.query(f"select count(*) as n from dws where dwid = '{d}'")[0]["n"]  # noqa: E731
        self.assertEqual((n(RUN), n(OTHER)), (15, 15))
        # sent again: already split, not split twice
        self.assertEqual(self.edit("split", None, to), {"state": "same"})
        self.assertEqual(self.edit("join", {"with": "00000000-0000-0000-0000-0000000000ff"}, None),
                         {"state": "conflict", "current": {"with": OTHER}})
        self.assertEqual(self.edit("join", {"with": OTHER}, None), {"state": "applied"})
        self.assertEqual(n(RUN), 30)
        self.assertEqual(self.edit("join", {"with": OTHER}, None), {"state": "same"})
        self.assertEqual(self.edit("split", None, {"at": T0 + 10, "run": OTHER})["state"], "refused")

    def test_a_second_save_before_publishing(self):
        """A page that saved a pin's icon and title, then saved again before
        it was published, sends them again from what it last saw published,
        with a move: they're already so, so only the move is checked."""
        self.sql(f"insert into run_pins values ('{RUN}', to_timestamp({T0 + 100}), 20.91, -156.4, 'Marked');")
        pin = f"pin:{(T0 + 100) * 1000}"
        first = {"icon": "🏄", "note": "Squiggles"}
        self.assertEqual(self.edit(pin, {"icon": None, "note": None}, first), {"state": "applied"})
        self.assertEqual(self.edit(pin, {"icon": None, "note": None, "t": T0 + 100}, {**first, "t": T0 + 60}),
                         {"state": "applied"})
        self.assertEqual(self.query(f"select icon, note, epoch(ts) - {T0} as t from run_pins_shown where dwid = '{RUN}'"),
                         [{"icon": "🏄", "note": "Squiggles", "t": 60}])
        # what's left to change still has to be from what it is
        was = self.edit(pin, {"icon": None, "note": None, "t": T0 + 100}, {**first, "t": T0 + 80})
        self.assertEqual(was["state"], "conflict")
        # and a key that is something else entirely still conflicts
        self.assertEqual(self.edit(pin, {"icon": None, "t": T0 + 60}, {"icon": "🐢", "t": T0 + 80})["state"], "conflict")

    def test_pins(self):
        """dwp #192: a note, a move along the track, a delete, an added pin,
        and all of them through a split, a join and the run's view."""
        self.sql(f"insert into run_pins values ('{RUN}', to_timestamp({T0 + 100}), 20.91, -156.4, 'Marked'), "
                 f"('{RUN}', to_timestamp({T0 + 250}), 20.91, -156.4, 'Marked');")
        pin = str((T0 + 100) * 1000)
        shown = lambda: self.query(  # noqa: E731
            f"select pin, epoch(ts) as t, note, moved, added from run_pins_shown where dwid = '{RUN}' order by ts")
        was = {"t": T0 + 100, "lat": 20.91, "lon": -156.4, "note": None, "deleted": False, "icon": None, "description": None, "on_track": True}
        self.assertEqual(self.edit(f"pin:{pin}", {"note": None}, {"note": "Big set"}), {"state": "applied"})
        self.assertEqual(self.edit(f"pin:{pin}", {"note": None}, {"note": "Big set"}), {"state": "same"})
        # a note is as written: a change of case is a change
        self.assertEqual(self.edit(f"pin:{pin}", {"note": "Big set"}, {"note": "big set"}), {"state": "applied"})
        self.assertEqual(self.edit(f"pin:{pin}", {"note": None}, {"note": "other"}),
                         {"state": "conflict", "current": {**was, "note": "big set"}})
        # moved along the track: to the trackpoint nearest that time
        self.assertEqual(self.edit(f"pin:{pin}", {"t": T0 + 100}, {"t": T0 + 121}), {"state": "applied"})
        self.assertEqual(self.query(f"select epoch(ts) as t, lat from pin_edits where pin = '{pin}'"),
                         [{"t": T0 + 121, "lat": 20.91}])
        self.assertEqual(shown()[0], {"pin": pin, "t": T0 + 121, "note": "big set", "moved": True, "added": False})
        self.assertEqual(self.edit(f"pin:{pin}", None, {"lat": 1, "lon": 2, "t": T0 + 10})["state"], "refused")
        self.assertEqual(self.edit(f"pin:{pin}", None, {"t": T0 + 9999})["state"], "refused")
        self.assertEqual(self.edit("pin:123", None, {"note": "x"})["state"], "refused")
        self.assertEqual(self.edit(f"pin:{pin}", None, {"note": "x" * 201})["state"], "refused")
        # an added pin: anywhere, made by its first edit (a device's UUID, any case)
        new = "0000000A-0000-0000-0000-00000000000B"
        self.assertEqual(self.edit(f"pin:{new}", None, {"note": "Turtle"})["state"], "refused")
        self.assertEqual(self.edit(f"pin:{new}", None, {"t": T0 + 200, "lat": 20.95, "lon": -156.45, "note": "Turtle"}),
                         {"state": "applied"})
        self.assertEqual(self.edit(f"pin:{new}", None, {"t": T0 + 200, "lat": 20.95, "lon": -156.45, "note": "Turtle"}),
                         {"state": "same"})
        # an icon: one emoji; 📍 is none; text isn't one
        self.assertEqual(self.edit(f"pin:{new}", {"icon": None}, {"icon": "🐢"}), {"state": "applied"})
        self.assertEqual(self.edit(f"pin:{new}", {"icon": None}, {"icon": "🐢"}), {"state": "same"})
        self.assertEqual(self.edit(f"pin:{new}", None, {"icon": "turtle"})["state"], "refused")
        self.assertEqual(self.edit(f"pin:{pin}", {"icon": None}, {"icon": "📍"}), {"state": "same"})
        self.assertEqual(self.query(f"select icon from run_pins_shown where pin = '{new.lower()}'"), [{"icon": "🐢"}])
        # a description beside the title
        self.assertEqual(self.edit(f"pin:{new}", {"description": None}, {"description": " Two humpbacks "}), {"state": "applied"})
        self.assertEqual(self.query(f"select note, description from run_pins_shown where pin = '{new.lower()}'"),
                         [{"note": "Turtle", "description": "Two humpbacks"}])
        self.assertEqual(self.edit(f"pin:{new}", None, {"description": "x" * 1001})["state"], "refused")
        # the shared cases' icons (testcases/pin-edits.json)
        cases = json.load(open(Path(__file__).resolve().parents[1] / "testcases" / "pin-edits.json"))
        self.assertEqual(cases["rule"]["icon_max_code_points"], edits.PIN_ICON_MAX)
        for c in cases["icons"]:
            if c.get("refused"):
                self.assertRaises(edits.Refused, edits.pin_icon, c["icon"])
            else:
                self.assertEqual(edits.pin_icon(c["icon"]), c["ok"], c["icon"])
        # on the track (Dustin 2026-12-26: explicit): an added pin at the
        # trackpoint nearest its time, whatever lat/lon came; off it, anywhere
        track = "00000000-0000-0000-0000-00000000aaaa"
        place = lambda: self.query(  # noqa: E731
            f"select epoch(ts) as t, lat, lon, on_track from run_pins_shown where pin = '{track}'")[0]
        self.assertEqual(self.edit(f"pin:{track}", None, {"on_track": True})["state"], "refused")  # no t
        self.assertEqual(self.edit(f"pin:{track}", None, {"t": T0 + 201, "on_track": True, "lat": 1, "lon": 2}),
                         {"state": "applied"})
        self.assertEqual(place(), {"t": T0 + 201, "lat": 20.91, "lon": -156.4, "on_track": True})
        self.assertEqual(self.edit(f"pin:{track}", {"t": T0 + 201}, {"t": T0 + 20}), {"state": "applied"})
        self.assertEqual(place(), {"t": T0 + 20, "lat": 20.9, "lon": -156.4, "on_track": True})
        self.assertEqual(self.edit(f"pin:{track}", {"on_track": True, "t": T0 + 20, "lat": 20.9, "lon": -156.4},
                                   {"on_track": False, "t": T0 + 30, "lat": 20.95, "lon": -156.45}),
                         {"state": "applied"})
        self.assertEqual(place(), {"t": T0 + 30, "lat": 20.95, "lon": -156.45, "on_track": False})
        self.assertEqual(self.edit(f"pin:{track}", {"on_track": False}, {"on_track": True}), {"state": "applied"})
        self.assertEqual(place(), {"t": T0 + 30, "lat": 20.91, "lon": -156.4, "on_track": True})
        self.assertEqual(self.edit(f"pin:{track}", {"on_track": False}, {"on_track": True}), {"state": "same"})
        self.assertEqual(self.edit(f"pin:{pin}", None, {"on_track": False})["state"], "refused")
        self.assertEqual(self.edit(f"pin:{pin}", {"on_track": True}, {"on_track": True}), {"state": "same"})
        self.assertEqual(self.edit(f"pin:{track}", {"deleted": False}, {"deleted": True}), {"state": "applied"})
        # deleted: gone from the view, and back
        later = str((T0 + 250) * 1000)
        self.assertEqual(self.edit(f"pin:{later}", {"deleted": False}, {"deleted": True}), {"state": "applied"})
        self.assertEqual([p["pin"] for p in shown()], [pin, new.lower()])
        self.assertEqual(self.edit(f"pin:{later}", {"deleted": True}, {"deleted": False}), {"state": "applied"})
        self.assertEqual(len(shown()), 3)
        # a split: pins and their edits follow their time
        self.assertEqual(self.edit("split", None, {"at": T0 + 150, "run": OTHER}), {"state": "applied"})
        where = lambda: {r["pin"]: r["dwid"] for r in self.query(  # noqa: E731
            "select pin, dwid::varchar as dwid from run_pins_shown")}
        self.assertEqual(where(), {pin: RUN, new.lower(): OTHER, later: OTHER})
        self.assertEqual(self.edit("join", {"with": OTHER}, None), {"state": "applied"})
        self.assertEqual(set(where().values()), {RUN})

    def test_gear_item(self):
        def item(frm, to):
            return edits.settle({"id": "e", "rider": "dustin", "run": None, "field": "gear-item:board", "from": frm, "to": to})
        gator = {"name": "Kalama Gator 105L", "retired": False, "for": []}
        self.assertEqual(item(gator, {"retired": True}), {"state": "applied"})
        self.assertEqual(item(gator, {"retired": True}), {"state": "same"})
        self.assertEqual(item({"name": "Kalama Gator 105L", "retired": False}, {"retired": False}),
                         {"state": "conflict", "current": {**gator, "retired": True}})
        self.assertEqual(item({"name": "kalama gator 105l", "for": []}, {"name": "Gator", "for": ["sup_foil"]}),
                         {"state": "applied"})
        self.assertEqual(self.query(f"select \"name\" from gear where id = '{GATOR}'"), [{"name": "Gator"}])
        self.assertEqual(item(None, {"name": "Axis Spitfire 1180", "retired": False, "for": []}), {"state": "applied"})
        self.assertEqual(item(None, {"name": "Axis Spitfire 1180", "retired": False, "for": []}), {"state": "same"})
        self.assertEqual(item({"name": "Axis Spitfire 1180"}, {"name": "gator"})["state"], "refused")

    def test_name(self):
        # The rider's name (dwp #213): as written, compared case and all.
        def name(frm, to, **kw):
            e = {"id": "e", "rider": "dustin", "run": None, "field": "name", "to": to, **kw}
            if frm is not ...:
                e["from"] = frm
            return edits.settle(e)
        self.sql("insert into riders (rider) values ('dustin');")
        shown = lambda: self.query("select name from riders where rider = 'dustin'")[0]["name"]  # noqa: E731
        self.assertEqual(name(None, " dustin s "), {"state": "applied"})
        self.assertEqual(shown(), "dustin s")
        self.assertEqual(name(None, "dustin s"), {"state": "same"})
        # A change of case is a change, not the same name.
        self.assertEqual(name("dustin s", "Dustin S"), {"state": "applied"})
        self.assertEqual(shown(), "Dustin S")
        self.assertEqual(name("dustin s", "Dusty"), {"state": "conflict", "current": "Dustin S"})
        self.assertEqual(name(..., "Dusty"), {"state": "applied"}, "no from: whatever it is")
        # Blank or null: no name, so the username is shown.
        self.assertEqual(name("Dusty", "  "), {"state": "applied"})
        self.assertIsNone(shown())
        self.assertEqual(name(None, "x" * 61)["state"], "refused")
        self.assertEqual(name(None, "two\nlines")["state"], "refused")
        self.assertEqual(name(None, 7)["state"], "refused")
        self.assertEqual(name(None, "Dusty", run=RUN)["state"], "refused")
        self.assertEqual(edits.settle({"id": "e", "rider": "nobody", "run": None, "field": "name", "to": "N"})["state"],
                         "refused")

    def test_a_field_must_be_its_subjects(self):
        def settle(field, subject, run=None):
            e = {"id": "e", "rider": "dustin", "run": run, "field": field, "to": "x"}
            if subject:
                e["subject"] = subject
            return edits.settle(e)
        self.assertEqual(settle("nickname", "rider"), {"state": "refused", "why": "unknown field: nickname"})
        self.assertEqual(settle("gear", "run", RUN), {"state": "refused", "why": "unknown field: gear"})
        self.assertEqual(settle("activity:sup", "run", RUN), {"state": "refused", "why": "unknown field: activity:sup"})
        self.assertEqual(settle("name", "gear"), {"state": "refused", "why": "name is the rider's, not the rider's gear"})
        self.assertEqual(settle("activity", "rider"), {"state": "refused", "why": "activity is a run's, not the rider's"})
        self.assertEqual(settle("gear-item:foil", "run", RUN),
                         {"state": "refused", "why": "gear-item is the rider's gear, not a run's"})
        # a row from before edits said: implied, as dwp-api has it
        self.assertEqual(edits.subject_of({"field": "gear-item:foil", "run": None}), "gear")
        self.assertEqual(edits.subject_of({"field": "name", "run": None}), "rider")
        self.assertEqual(edits.subject_of({"field": "activity", "run": RUN}), "run")

    def test_the_bot_answers_and_publishes_once(self):
        sent, said, published = [], [], []
        e = edits.Edits(lambda eid, out: sent.append((eid, out)), said.append, lambda: published.append(1))
        e.QUIET = 60  # nothing published while edits keep coming
        base = {"rider": "dustin", "run": RUN, "state": "queued"}
        e.on({"edit": {**base, "id": "a", "field": "activity", "from": "sup_foil", "to": "wing"}})
        e.on({"edit": {**base, "id": "b", "field": "downwind", "from": True, "to": False}})
        e.on({"edit": {**base, "id": "c", "field": "activity", "from": "wing", "to": "nope"}})
        e.on({"edit": {**base, "id": "a", "field": "activity", "from": "sup_foil", "to": "wing", "state": "applied"}})
        self.assertEqual([(i, o["state"]) for i, o in sent], [("a", "applied"), ("b", "applied"), ("c", "refused")])
        self.assertIn("refused", said[-1])
        self.assertEqual(published, [])
        self.assertIsNotNone(e.timer)  # one publish waiting, for all of them
        e.timer.cancel()
        e.publish_now()
        self.assertEqual(published, [1])

    def test_an_edit_to_a_phones_run_waits_for_its_import(self):
        upload = "00000000-0000-0000-0000-0000000000aa"
        sent, said = [], []
        e = edits.Edits(lambda eid, out: sent.append((eid, out)), said.append, lambda: None)
        e.RETRY = 3600
        base = {"rider": "dustin", "run": upload, "state": "queued", "received": edits.time.time()}
        e.on({"edit": {**base, "id": "w", "field": "activity", "from": "sup_foil", "to": "wing"}})
        self.assertEqual(sent, [])
        self.assertIn("w", e.waiting)
        self.assertIsNotNone(e.retry_timer)
        e.retry_timer.cancel()
        e.retry_now()  # still not imported: waits on
        self.assertEqual(sent, [])
        e.retry_timer.cancel()
        # imported as RUN: settles on it
        self.sql(f"insert into app_uploads values ('{upload}', 'dustin', '{RUN}', now());")
        e.retry_now()
        self.assertEqual(sent, [("w", {"state": "applied"})])
        self.assertEqual(e.waiting, {})
        self.assertEqual(self.row()["activity"], "wing")
        if e.timer:
            e.timer.cancel()

    def test_a_phones_run_that_isnt_coming(self):
        upload = "00000000-0000-0000-0000-0000000000bb"
        never = "00000000-0000-0000-0000-0000000000cc"
        self.sql(f"insert into app_uploads values ('{upload}', 'walter', '{RUN}', now());")
        # another rider's upload
        self.assertEqual(self.edit("activity", "sup_foil", "wing", run=upload)["state"], "refused")
        # nothing came of it in a month
        old = edits.settle({"id": "o", "rider": "dustin", "run": never,
                            "field": "activity", "from": "sup_foil", "to": "wing", "received": 0})
        self.assertEqual(old["state"], "refused")
        with self.assertRaises(edits.Waiting):
            self.edit("activity", "sup_foil", "wing", run=never)

    def test_delete_and_bring_back_by_redoing_the_upload(self):
        upload, phone = "00000000-0000-0000-0000-0000000000dd", "00000000-0000-0000-0000-0000000000ee"
        sha = "ab" * 32
        self.sql(f"insert into app_uploads values ('{upload}', 'dustin', '{RUN}', now()), "
                 f"('{phone}', 'dustin', '{RUN}', now());"
                 f"insert into matrix_imports values ('{sha}', 'dustin', '{RUN}', now());"
                 f"insert into run_trims values ('{RUN}', null, null, 'x', now());")
        # not theirs: left alone
        self.assertEqual(self.edit("deleted", False, True, rider="walter")["state"], "refused")
        self.assertEqual(self.edit("deleted", False, "yes")["state"], "refused")
        self.assertEqual(self.edit("deleted", False, True), {"state": "applied"})
        n = lambda t, c="dwid": self.query(f"select count(*) as n from {t} where {c} = '{RUN}'")[0]["n"]  # noqa: E731
        self.assertEqual((n("dwlist", "id"), n("dws"), n("run_gear"), n("run_trims")), (0, 0, 0, 0))
        # the records stay, so nothing imports it again on its own
        self.assertEqual((n("app_uploads"), n("matrix_imports")), (2, 1))
        self.assertEqual(self.edit("deleted", False, True), {"state": "same"})
        # by its upload's id too
        self.assertEqual(self.edit("deleted", False, True, run=upload), {"state": "same"})
        asked, submitted = [], []
        archive = {f"x/matrix/dustin/{sha}.json": b'{"name": "Mon.gpx", "foil": "Orca"}'}

        def rclone(*args, data=None):
            if args[0] == "cat":
                return (True, archive[args[1]], b"") if args[1] in archive else (False, b"", b"not found")
            Path(args[2]).write_text("<gpx/>")
            return True, b"", b""
        with mock.patch.object(edits.phone_uploads, "_backend", lambda path, method="GET": asked.append((path, method))), \
                mock.patch.object(edits.originals, "archive", lambda: "x"), \
                mock.patch.object(edits.originals, "_rclone", rclone), \
                mock.patch.object(edits.import_queue, "submit", lambda *a, **k: submitted.append((a[1:], k))):
            self.assertEqual(self.edit("deleted", True, False), {"state": "applied"})
        self.assertEqual(asked, [(f"uploads/reimport?id={upload}", "POST"), (f"uploads/reimport?id={phone}", "POST")])
        self.assertEqual(submitted, [(("dustin", "lost"), {"sha": sha, "name": "Mon.gpx", "foil": "Orca",
                                                           "board": "unspecified", "activity": ""})])
        # the room file's record goes, so its import records the new run
        self.assertEqual(n("matrix_imports"), 0)
        # nothing kept: nothing to bring it back from
        self.sql("delete from app_uploads;")
        self.assertEqual(self.edit("deleted", True, False)["state"], "refused")

    def test_bringing_back_fails_when_nothing_can_be_imported(self):
        upload = "00000000-0000-0000-0000-0000000000dd"
        self.sql(f"insert into app_uploads values ('{upload}', 'dustin', '{RUN}', now());"
                 f"delete from dwlist where id = '{RUN}';")

        def gone(path, method="GET"):
            raise edits.urllib.error.HTTPError(path, 404, "no GPX kept", {}, None)
        with mock.patch.object(edits.phone_uploads, "_backend", gone):
            self.assertEqual(self.edit("deleted", True, False)["state"], "failed")

        # dwp-api away: nothing decided, the edit waits (dwp #226)
        def away(path, method="GET"):
            raise edits.urllib.error.URLError("refused")
        with mock.patch.object(edits.phone_uploads, "_backend", away):
            with self.assertRaises(edits.Unavailable):
                self.edit("deleted", True, False)


if __name__ == "__main__":
    unittest.main()


class ConflictTest(unittest.TestCase):
    def test_a_write_conflict_is_tried_again(self):
        answers = [(False, "TransactionContext Error: Conflict on update"), (True, "")]
        with mock.patch.object(edits.run_edits, "run", side_effect=lambda *a, **k: answers.pop(0)) as run, \
                mock.patch.object(edits.time, "sleep"):
            edits.change("select 1;")
        self.assertEqual(run.call_count, 2)

    def test_a_mistake_fails_and_the_rest_wait(self):
        # the database answers, so the error is in what was asked: failed
        with mock.patch.object(edits.run_edits, "run", return_value=(False, "Binder Error: no such column")) as run, \
                mock.patch.object(edits.common, "reachable", return_value=True):
            with self.assertRaises(edits.Failed):
                edits.change("select 1;")
        self.assertEqual(run.call_count, 1)
        # the database away: nothing decided, tried again later (dwp #226)
        with mock.patch.object(edits.run_edits, "run", return_value=(False, "IO Error: connection refused")), \
                mock.patch.object(edits.common, "reachable", return_value=False):
            with self.assertRaises(edits.Unavailable):
                edits.change("select 1;")
        # a conflict that lasts waits too
        with mock.patch.object(edits.run_edits, "run", return_value=(False, "Conflict on update")) as run, \
                mock.patch.object(edits.time, "sleep"):
            with self.assertRaises(edits.Unavailable):
                edits.change("select 1;")
        self.assertEqual(run.call_count, edits.CONFLICT_TRIES)


class DatabaseAwayTest(unittest.TestCase):
    """A read that fails is never an answer (dwp #226): the edit waits,
    unanswered, and settles once the database is back."""

    def failing(self, cmd, **kw):
        return edits.common.subprocess.CompletedProcess(cmd, 1, "", "IO Error: Could not connect")

    def test_a_failed_read_raises_under_strict(self):
        with mock.patch.object(edits.common.subprocess, "run", self.failing), \
                mock.patch.object(edits.common, "reachable", return_value=False):
            self.assertEqual(edits.run_edits.query("select 1"), [])  # outside strict, as the bot's commands had it
            with edits.strict(), self.assertRaises(edits.Unavailable):
                edits.run_edits.query("select 1")
        with mock.patch.object(edits.common.subprocess, "run", self.failing), \
                mock.patch.object(edits.common, "reachable", return_value=True):
            with edits.strict(), self.assertRaises(RuntimeError) as err:
                edits.run_edits.query("select nope")
            self.assertNotIsInstance(err.exception, edits.Unavailable)

    def test_clearing_gear_while_away_waits(self):
        # Before #226, run_gear read no rows and the edit came back "same".
        sent, said = [], []
        e = edits.Edits(lambda eid, out: sent.append((eid, out)), said.append, lambda: None)
        e.RETRY, e.SAY_AWAY = 3600, 0
        edit = {"id": "g", "rider": "dustin", "run": RUN, "state": "queued",
                "field": "gear:foil", "from": "Gator", "to": None}
        with mock.patch.object(edits.common.subprocess, "run", self.failing), \
                mock.patch.object(edits.common, "reachable", return_value=False):
            e.on({"edit": edit})
        self.assertEqual(sent, [])
        self.assertIn("g", e.waiting)
        self.assertEqual(len(said), 1)  # the admin room hears once
        e.retry_timer.cancel()
        with mock.patch.object(edits, "settle", return_value={"state": "applied"}):
            e.retry_now()
        self.assertEqual(sent, [("g", {"state": "applied"})])
        self.assertEqual(e.waiting, {})
        if e.timer:
            e.timer.cancel()
