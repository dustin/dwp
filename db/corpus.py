"""The reference processing of testcases/runs/ (dwp #176): what the server
does to a run, from its GPX to its stats, run here on the corpus so the
apps' own implementations have something exact to match.

Two layers, as on the server:

  filtered(run)  the GPX through gpxconvert/gpx_filter.py, the columns
                 import.sql takes (dwp_publish.IMPORT_CSV_COLS)
  points(run)    the trackpoints dws holds: filtered(run) plus each point's
                 nearest land (nearest_land.py) and the speed over the km
                 before it (avg_speed_1k.py); or, for a run exported with
                 its stored points (points/<dwid>.csv.gz), those
  stats(runs)    run-stats.sql over points(run) with the run's trims,
                 dropped readings and synthesized points, against the
                 corpus's rules.json.gz, in a scratch database made from
                 schema.sql: the columns runs.json has

    python3 corpus.py check            compare stats() with runs.json
    python3 corpus.py expect           write filtered/<dwid>.csv.gz, and
                                       filter-cases/<name>.csv.gz

filter-cases.json (dwp #211) lists GPX files that are only for the GPX
filter, with no run in the database: tracks from other recorders, and real
tracks altered to have what the apps' own don't (time zone offsets, gaps,
GPS spikes, hdop, points out of order, split segments). filter_case(name)
is gpx_filter.py's rows for one.

The expect files are what the apps' GPX filters must reproduce; test_corpus
checks they are what gpx_filter.py makes now. Needs the duckdb CLI.
"""

import csv
import gzip
import io
import json
import math
import os
import subprocess
import sys
import tempfile
from datetime import datetime
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "gpxconvert"))
import dwp_publish  # noqa: E402

CORPUS = os.path.join(os.path.dirname(HERE), "testcases", "runs")
TZ = ZoneInfo("Pacific/Honolulu")

# What the apps' filters reproduce, per point: import.sql's columns.
FILTERED = dwp_publish.IMPORT_CSV_COLS
# dws as the corpus carries it (points/*.csv.gz and points()).
POINT_COLS = ["tsi", "lat", "lon", "speed", "hr", "distance",
              "nearest_land_lat", "nearest_land_lon", "avg_speed_1k"]
STAMPS = {"longest_segment_start", "longest_segment_end", "course_start", "course_end"}
# Per stat, how close counts as the same (absolute): doubles summed in a
# different order differ in the last bits, nothing more.
TOLERANCE = {"default": 1e-6, "distance_km": 1e-9}


def load(corpus=CORPUS):
    with open(os.path.join(corpus, "runs.json")) as f:
        runs = json.load(f)["runs"]
    return runs, load_rules(corpus)


def load_rules(corpus=CORPUS):
    """rules.json.gz (runs/run-rules.json's format, dwp_publish.run_rules)
    as {"beaches", "edges", "lines", "coast"}, the edges as dicts."""
    with gzip.open(os.path.join(corpus, "rules.json.gz"), "rt") as f:
        r = json.load(f)
    r["edges"] = [dict(zip(("beach", "part", "poly", "ax", "ay", "bx", "by"), e)) for e in r["edges"]]
    r["lines"] = [dict(zip(("beach", "kind", "ax", "ay", "bx", "by"), e)) for e in r["lines"]]
    return r


def _num(v):
    return float(v) if v not in (None, "") else None


def filtered(run, corpus=CORPUS):
    """gpx_filter.py's rows for the run's GPX, as {column: value} with
    import.sql's columns; None when the corpus has no GPX of it."""
    path = os.path.join(corpus, "gpx", run["dwid"] + ".gpx.gz")
    if not os.path.exists(path):
        return None
    return _filter_gz(path)


def _filter_gz(path):
    """gpx_filter.py's rows for a gzipped GPX, import.sql's columns; none
    for a track with no timed point (gpx_filter.py exits; the apps make
    nothing of it)."""
    import gpx_filter
    with tempfile.TemporaryDirectory() as d:
        gpx = os.path.join(d, "run.gpx")
        with open(gpx, "wb") as f:
            f.write(gzip.decompress(open(path, "rb").read()))
        args = gpx_filter.build_arg_parser().parse_args([gpx])
        try:
            rows, _ = gpx_filter.run_pipeline(gpx, args)
        except SystemExit:
            rows = []
    return [{c: r[c] for c in FILTERED} for r in rows]


def filter_cases(corpus=CORPUS):
    """filter-cases.json's cases: [{"name", "why"}]."""
    with open(os.path.join(corpus, "filter-cases.json")) as f:
        return json.load(f)["cases"]


def filter_case(name, corpus=CORPUS):
    """gpx_filter.py's rows for filter-cases/<name>.gpx.gz."""
    return _filter_gz(os.path.join(corpus, "filter-cases", name + ".gpx.gz"))


def write_filtered(rows, dest):
    buf = io.StringIO()
    w = csv.writer(buf, lineterminator="\n")
    w.writerow(FILTERED)
    for r in rows:
        w.writerow(["" if r[c] is None else r[c] for c in FILTERED])
    with open(dest, "wb") as f:
        f.write(gzip.compress(buf.getvalue().encode(), mtime=0))


def read_csv_gz(path):
    with gzip.open(path, "rt", newline="") as f:
        return list(csv.DictReader(f))


def stored_points(run, corpus=CORPUS):
    """The run's trackpoints as the corpus has them from dws, or None."""
    stored = os.path.join(corpus, "points", run["dwid"] + ".csv.gz")
    if not os.path.exists(stored):
        return None
    return [{c: (int(r[c]) if c == "hr" and r[c] else _num(r.get(c))) for c in POINT_COLS}
            for r in read_csv_gz(stored)]


def points(run, corpus=CORPUS, stored=True):
    """The run's trackpoints as dws holds them, [{POINT_COLS}]: the
    corpus's stored ones if it has them (and stored), else made from its
    GPX as the importer makes them; None with neither."""
    if stored:
        p = stored_points(run, corpus)
        if p is not None:
            return p
    rows = filtered(run, corpus)
    if rows is None:
        return None
    import avg_speed_1k
    import nearest_land
    pos = [(r["lat_filtered"], r["lon_filtered"]) for r in rows]
    near = nearest_land.nearest_land(pos)
    avg = avg_speed_1k.avg_speed_1k([(r["distance_cumulative_m"], r["speed_final_kmh"]) for r in rows])
    out = []
    for r, p, a in zip(rows, pos, avg):
        nl = near.get(p, (None, None))
        out.append({"tsi": datetime.fromisoformat(r["time_utc"]).timestamp(),
                    "lat": r["lat_filtered"], "lon": r["lon_filtered"], "speed": r["speed_final_kmh"],
                    "hr": r["hr"] or None, "distance": r["distance_cumulative_m"],
                    "nearest_land_lat": nl[0], "nearest_land_lon": nl[1], "avg_speed_1k": a})
    return out


def _edges_sql(beaches):
    be = [(e["beach"], e["part"], e["poly"], e["ax"], e["ay"], e["bx"], e["by"]) for e in beaches["edges"]]
    ce = [(e["beach"], e["kind"], e["ax"], e["ay"], e["bx"], e["by"]) for e in beaches["lines"]]
    return (dwp_publish.temp_table("beach_edges", [
                ("beach", "UUID"), ("part", "INTEGER"), ("poly", "BOOLEAN"),
                ("ax", "DOUBLE"), ("ay", "DOUBLE"), ("bx", "DOUBLE"), ("by", "DOUBLE")], be) + "\n"
            + dwp_publish.temp_table("course_edges", [
                ("beach", "UUID"), ("kind", "VARCHAR"),
                ("ax", "DOUBLE"), ("ay", "DOUBLE"), ("bx", "DOUBLE"), ("by", "DOUBLE")], ce) + "\n")


def _duckdb(db, sql):
    r = subprocess.run(["duckdb", db, "-bail", "-json"], input=sql, capture_output=True, text=True)
    if r.returncode != 0 or "Error" in r.stderr:
        raise RuntimeError(r.stderr[:4000])
    rows = dwp_publish.all_json(r.stdout)
    return rows[-1] if rows else []


def stats(runs, beaches, pts):
    """run-stats.sql's dwlist row for each run, {dwid: row}; pts is
    {dwid: points(run)} for the runs to compute."""
    stat_cols = [c for c in runs[0] if c in STAMPS or c in _stat_names(runs)]
    with tempfile.TemporaryDirectory() as d:
        db = os.path.join(d, "c.duckdb")
        _duckdb(db, open(os.path.join(HERE, "schema.sql")).read())
        csvp = os.path.join(d, "dws.csv")
        with open(csvp, "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["dwid", "ts", "date", "time"] + POINT_COLS)
            for dwid, ps in pts.items():
                for p in ps:
                    t = datetime.fromtimestamp(p["tsi"], TZ)
                    w.writerow([dwid, t.isoformat(), t.date().isoformat(), t.time().isoformat()]
                               + ["" if p[c] is None else repr(p[c]) for c in POINT_COLS])
        sql = [f"insert into dws by name select * replace (dwid::uuid as dwid, ts::timestamptz as ts) "
               f"from read_csv('{csvp}', all_varchar = false, header = true, "
               f"types = {{'dwid': 'VARCHAR', 'ts': 'VARCHAR', 'date': 'DATE', 'time': 'TIME', "
               + ", ".join(f"'{c}': '{'INTEGER' if c == 'hr' else 'DOUBLE'}'" for c in POINT_COLS)
               + "});"]
        for r in runs:
            if r["dwid"] not in pts:
                continue
            q = dwp_publish.sql_str
            sql.append(f"insert into dwlist (id, rider, activity, downwind) values "
                       f"({q(r['dwid'])}, {q(r['rider'])}, {q(r['activity'])}, {str(bool(r['downwind'])).lower()});")
            for t in r["trims"]:
                sql.append(f"insert into run_trims (dwid, start_ts, end_ts, reason) values ({q(r['dwid'])}, "
                           f"{_ts(t['start_ts'])}, {_ts(t['end_ts'])}, {q(t['reason'])});")
            for x in r["dropped"]:
                sql.append(f"insert into speed_exclusions (dwid, ts, speed) values "
                           f"({q(r['dwid'])}, {_ts(x['ts'])}, {x['speed']!r});")
            for s in r["synth"]:
                sql.append(f"insert into synth_points (dwid, tsi, ts, lat, lon, distance) values ({q(r['dwid'])}, "
                           f"{s['tsi']!r}, {_ts(s['tsi'])}, {s['lat']!r}, {s['lon']!r}, {s['distance']!r});")
        ids = ", ".join(f"({dwp_publish.sql_str(i)}::uuid)" for i in pts)
        sql.append(_edges_sql(beaches))
        sql.append(f"create temp table restat as select * from (values {ids}) v(dwid);")
        sql.append(dwp_publish.read_sql("run-stats.sql"))
        sel = ", ".join(f"epoch(d.{c}) as {c}" if c in STAMPS else f"d.{c}" for c in stat_cols)
        sql.append(f"select d.id::varchar as dwid, {sel}, bs.\"name\" as start_beach, be.\"name\" as end_beach "
                   "from dwlist d left join beaches bs on bs.id = d.start_pos "
                   "left join beaches be on be.id = d.end_pos order by 1;")
        # beaches for the names: the corpus's list
        names = [(b["id"], b["name"], b["region"]) for b in beaches["beaches"]]
        pre = dwp_publish.temp_table("corpus_beaches", [("id", "UUID"), ("name", "VARCHAR"),
                                                         ("region", "VARCHAR")], names)
        pre += "\ninsert into beaches (id, \"name\", region) select * from corpus_beaches;\n"
        rows = _duckdb(db, pre + "\n".join(sql))
    return {r.pop("dwid"): r for r in rows}


def _ts(v):
    return "null" if v is None else f"to_timestamp({v!r})"


def _stat_names(runs):
    skip = {"dwid", "rider", "activity", "downwind", "why", "trims", "dropped", "synth",
            "start_beach", "end_beach", "gpx", "points",
            "paused_sec"}  # the recorder's, not run-stats.sql's
    return [c for c in runs[0] if c not in skip]


def differences(want, got):
    """[(column, want, got)] where got isn't want within TOLERANCE."""
    out = []
    for c, w in want.items():
        g = got.get(c)
        if w is None or g is None:
            if w != g:
                out.append((c, w, g))
            continue
        if isinstance(w, str) or isinstance(g, str):
            if w != g:
                out.append((c, w, g))
            continue
        tol = TOLERANCE.get(c, TOLERANCE["default"])
        if not math.isclose(w, g, rel_tol=1e-9, abs_tol=tol):
            out.append((c, w, g))
    return out


def point_differences(want, got):
    """Where trackpoints made from the GPX aren't the stored ones."""
    if len(want) != len(got):
        return [("points", len(want), len(got))]
    out = []
    for i, (w, g) in enumerate(zip(want, got)):
        out += [(f"point {i} {c}", a, b) for c, a, b in differences(w, g)]
    return out[:20]


def check(corpus=CORPUS):
    """Every run's differences between runs.json and stats(), and between
    its stored trackpoints and those made from its GPX, {dwid: [...]}."""
    runs, beaches = load(corpus)
    pts, out = {}, {}
    for r in runs:
        p = points(r, corpus)
        if p:
            pts[r["dwid"]] = p
            if (os.path.exists(os.path.join(corpus, "gpx", r["dwid"] + ".gpx.gz"))
                    and stored_points(r, corpus) is not None):
                out[r["dwid"]] = point_differences(p, points(r, corpus, stored=False))
    got = stats(runs, beaches, pts)
    for r in runs:
        if r["dwid"] not in pts:
            continue
        want = {c: r.get(c) for c in _stat_names(runs) + ["start_beach", "end_beach"]}
        out[r["dwid"]] = out.get(r["dwid"], []) + differences(want, got.get(r["dwid"], {}))
    return out


def expect(corpus=CORPUS):
    runs, _ = load(corpus)
    os.makedirs(os.path.join(corpus, "filtered"), exist_ok=True)
    n = 0
    for r in runs:
        rows = filtered(r, corpus)
        if rows is not None:
            write_filtered(rows, os.path.join(corpus, "filtered", r["dwid"] + ".csv.gz"))
            n += 1
    for c in filter_cases(corpus):
        write_filtered(filter_case(c["name"], corpus),
                       os.path.join(corpus, "filter-cases", c["name"] + ".csv.gz"))
        n += 1
    print(f"corpus: wrote {n} filtered tracks")


def main(argv):
    if argv[:1] == ["expect"]:
        expect()
    elif argv[:1] == ["check"]:
        bad = 0
        for dwid, diffs in check().items():
            for c, w, g in diffs:
                print(f"{dwid} {c}: runs.json {w!r}, computed {g!r}")
            bad += bool(diffs)
            if not diffs:
                print(f"{dwid} ok")
        sys.exit(1 if bad else 0)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
