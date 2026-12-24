#!/usr/bin/env python3
"""Plain-English questions about, and changes to, a rider's runs.

matrix-bot's "!ask" sends the words to a local model (Ollama), which turns
them into JSON (see SYSTEM): a question becomes one DuckDB SELECT, a change
becomes a SELECT picking the runs plus the fields to set. Neither touches
the database directly:

  * Every SELECT runs in its own in-memory duckdb with only the asking
    rider's runs in it (table runs, copied out of the database first) and
    external access turned off, so it can't see anyone else's runs or read
    or write any file, whatever the model wrote.
  * A change only proposes: the bot shows the runs it picked, before and
    after, and a room admin's ✅ on that message applies it, as one
    transaction that updates those ids for that rider and the EDITABLE fields
    only (see apply_sql).

Only the Python standard library, like db/.
"""

import json
import os
import re
import subprocess
import urllib.request

from common import log
from run_edits import gear_sql_runs

# What the model sees of a run: table runs. Dates and times are Hawaii local.
RUN_COLUMNS = """\
rider varchar, id varchar, date date, time time, start_beach varchar, end_beach varchar,
region varchar, board varchar, foil varchar, foil_confidence varchar,
activity varchar, downwind boolean,
name varchar, description varchar, distance_km double,
distance_on_foil double, duration_sec double, duration_on_foil double,
avg_speed_kmh double, max_speed_1k double, avg_foiling_hr double,
max_hr double, paddle_up_count int, start_island varchar, end_island varchar,
with_riders varchar[]"""

# Rough boxes (lat, lat, lon, lon) around each island and its near water,
# checked in order, for where a run starts and ends: runs away from any
# known beach have no beach or region, so this is all that says where they
# were. Plain spellings, so the model's SQL needn't quote an ʻokina.
ISLANDS = [("Kahoolawe", 20.47, 20.62, -156.72, -156.50),
           ("Maui", 20.50, 21.10, -156.72, -155.90),
           ("Lanai", 20.68, 20.98, -157.10, -156.72),
           ("Molokai", 20.98, 21.30, -157.35, -156.60),
           ("Oahu", 21.15, 21.80, -158.40, -157.55),
           ("Kauai", 21.70, 22.35, -160.35, -159.20),
           ("Hawaii", 18.85, 20.35, -156.15, -154.75)]


def island_sql(lat, lon):
    """A CASE naming the ISLANDS box lat, lon falls in, 'elsewhere', or null."""
    return ("case " + "".join(f"when {lat} between {a} and {b} and {lon} between {c} and {d} then '{n}' "
                              for n, a, b, c, d in ISLANDS)
            + f"when {lat} is not null then 'elsewhere' end")


SNAPSHOT_SQL = ("""\
with r as (from dwlist_resolved where rider in ({riders})),
ends as (select dwid, arg_min(lat, ts) as lat0, arg_min(lon, ts) as lon0,
                arg_max(lat, ts) as lat1, arg_max(lon, ts) as lon1
         from dws where dwid in (select id from r) group by dwid)
select rider, id::varchar as id, date, time, start_beach, end_beach, region, board,
       foil, foil_confidence, activity, downwind, name, description, distance_km,
       distance_on_foil, duration_sec, duration_on_foil, avg_speed_kmh,
       max_speed_1k, avg_foiling_hr, max_hr, paddle_up_count, """
    + island_sql("e.lat0", "e.lon0") + " as start_island, "
    + island_sql("e.lat1", "e.lon1") + " as end_island\n"
    "from r left join ends e on e.dwid = r.id")

# Runs that went together (as db/export-lists.sql's together.csv): same
# start beach, overlapping by at least ten minutes, among riders only.
TOGETHER_SQL = """\
select a.rider, a.id::varchar as id, b.rider as other_rider, b.id::varchar as other_id,
       round(least(a.ts + a.duration_sec, b.ts + b.duration_sec) - greatest(a.ts, b.ts)) as overlap_sec
from dwlist a join dwlist b
  on b.rider <> a.rider and b.start_pos = a.start_pos
 and b.ts < a.ts + a.duration_sec and a.ts < b.ts + b.duration_sec
where a.rider in ({riders}) and b.rider in ({riders})
  and a.downwind and b.downwind
  and least(a.ts + a.duration_sec, b.ts + b.duration_sec) - greatest(a.ts, b.ts) >= 600"""

# The other gear on riders' runs (tail, wing, ...): one row per run and
# piece, for every kind but foil and board, which SNAPSHOT_SQL has already.
GEAR_SQL = """\
select rg.dwid::varchar as id, g.kind, g."name" as "name"
from run_gear rg join gear g on g.id = rg.gear_id join dwlist d on d.id = rg.dwid
where d.rider in ({riders}) and g.kind not in ('foil', 'board')"""

# Every gear kind besides foil and board, so a change can set one nobody
# has used yet (gear kinds are data, dwp #187).
KINDS_SQL = """\
select kind, "name" from gear_kinds where kind not in ('foil', 'board') order by rank nulls last, kind"""

# Fields a change may set, and the values each may take (None: any text).
# Each gear kind (kinds()) may be set too, like foil and board.
EDITABLE = {"foil": None, "foil_confidence": {"high", "medium", "low"},
            "board": None, "name": None, "description": None}
# The EDITABLE fields that are dwlist columns; the rest are gear.
PLAIN = ("foil_confidence", "name", "description")

SYSTEM = """\
You turn a downwind foil rider's message to a chat bot into JSON. The
rider asking is {me} ("I", "me", "my" mean {me}). The bot runs your SQL in
DuckDB over these tables, which hold only the runs of {riders}:

  runs({columns})
  together(rider, id, other_rider, other_id, overlap_sec): one row per
    PAIR of runs that went together (same start beach, overlapping in
    time), listed both ways round; join (rider, id) to runs for details.
    Never COUNT(*) over together to count runs: each outing is in it once
    per pair of riders, both ways.

runs.with_riders is the sorted list of other riders who went on that run
(empty if none). To count or find runs done together, count one rider's
runs, never pairs: "how many runs did A, B and I do together" is
  select count(*) from runs where rider = '{me}'
    and list_has_all(with_riders, ['a', 'b'])
and "runs with anyone" is len(with_riders) > 0.

Filter runs by rider for a question about one rider ("my longest run":
where rider = '{me}').

activity is what was ridden (an activities table slug, usually sup_foil)
and downwind says whether the run was a downwinder. Only downwinds count:
add "and downwind" to any count, total, record or average a question asks
for, unless it asks about runs that weren't downwinds.

distance_km is km, distance_on_foil METERS (divide by 1000 for km),
duration_* seconds, speeds km/h (max_speed_1k is the fastest 1 km),
heart rates bpm. region is one of: {regions}. start_island and
end_island are where a run began and ended: {islands} or 'elsewhere'
(plain spellings: 'Oahu' for Oʻahu, 'Molokai' for Molokaʻi); use them for
any island but Maui, where beaches and regions are more exact. A trip,
camp, race or event somewhere means the runs there (and on those dates),
also matched against name and description. In SQL strings write a quote
as two ('O''ahu'), never \\'. Never write a foil, board or run name in
the SQL itself: put each name in "params" and write $1, $2, ... for it
(board = $1 with "params": ["Gator 7'8\\""]), so its quotes are safe. Use
dayname(date) for days of the week (isodow(date) to order them, Monday
first) and monthname(date) for months. This is DuckDB, not MySQL. A run goes from start_beach to end_beach;
"went to X" means either one, and a loose place name means the closest
beach in the list below ("the harbor" is Kahului Harbor); a beach (and region) is null for a run away
from any known beach. foil is null or 'unknown' when not known.
Today is {today} (Hawaii). Beaches: {beaches}.
Their foils: {foils}. Boards: {boards}.{gear}

A message that says what runs had or were on ("all my runs at Maliko with
an F4 foil were on the 125S tail") is an edit setting that, even with no
verb in it. "Before I got X" (or "until I got X") means runs dated before
their first run with X, "since/after I got X" from that date on:
  date < (select min(date) from runs where rider = '{me}' and tail = $1)
with "params": ["<the name of X>"] (with tail the column that holds X; the gear lists above give each
piece's first and last dates). "An F4 foil" means any of their foils
whose name says F4 (foil ilike '%F4%'). So "all my runs on Maliko with an
F4 foil before I got the 125XS tail were on the 125S tail" is
  {{"kind": "edit", "steps": [{{"sql": "select id from runs where rider = '{me}'
    and (start_beach ilike '%Maliko%') and foil ilike '%F4%' and date <
    (select min(date) from runs where rider = '{me}' and tail = $1)",
    "params": ["F4 125XS"], "set": {{"tail": "125S"}}, "count": null}}]}}
Don't ask about these phrasings; they're clear.

Answer with exactly one of:
  {{"kind": "query", "sql": "<one SELECT over runs answering the question>", "params": [<names for $1, $2, ...>]}}
  {{"kind": "edit", "steps": [{{"sql": "<one SELECT id FROM runs WHERE ... picking the runs to change>",
    "params": [<names for $1, $2, ...>],
    "set": {{"<field>": "<value>", ...}}, "count": <how many runs the message says, or null>}}, ...]}}
  {{"kind": "unclear", "say": "<a short question back to the rider>"}}
To pick runs by their current board or foil, match the name they have now
(from the lists above), not the new one the message gives.
An edit has one step per different change, with SELECTs that pick
different runs: "my unknown-foil runs until September were the X, after
that the Y" is two steps, one setting foil X on the unknown-foil runs
before September and one setting foil Y on those from September on. Keep
every condition the message gives (unknown foil, a place) in each step.
A month with no year is its latest one before today. Set count to 1
when the message means one run ("that run", "a run", "the run"). A
change to runs done with someone must pick them through with_riders or
together, and can use the other rider's run too: "A and I did a run
together where I used her 716; set her foil to X for that run" (asked by
{me}) picks A's run whose matching run of {me}'s was on the 716:
  select a.id from runs a join together t on t.rider = a.rider and t.id = a.id
    join runs b on b.rider = t.other_rider and b.id = t.other_id
  where a.rider = 'a' and b.rider = '{me}' and b.foil ilike '%716%'
If that still picks more than the message means, ask (kind unclear).
An edit may set only: foil, foil_confidence ('high', 'medium' or 'low':
how sure the rider is of the foil), board, name, description{kinds_set}. The foil is
the hydrofoil (front wing and mast, e.g. Axis ART 999, F-One Eagle X 900); the
board is what they stand on (e.g. Kalama Gator 95).{tail_note} When the message says
foil, set foil, never board. Write foil as the rider wrote it; the bot
matches it to a known foil, or adds it as a new one when none matches
(same for board). Use only the
columns above, and keep SELECTs to what the answer needs (at most 20 rows).
When the answer is particular runs (the first, the longest, last week's),
select their id too, so the bot can link them.
"""

ANSWER = """\
A rider asked: {question}
The bot ran this SQL over their runs:
{sql}
and got these rows (JSON): {rows}
Answer the rider in one or two short, plain sentences from those rows only.
Use 24-hour times without seconds, km to one decimal, and ISO 8601 dates
(2025-05-23). Don't mention ids; the bot links the runs itself. If there
are no rows, say so plainly. No preamble."""


class AskError(Exception):
    pass


def sql_str(v):
    return "'" + str(v).replace("'", "''") + "'"


def bind(sql, params):
    """sql with each $N replaced by params[N-1] as a quoted SQL string, so
    names with ' or " in them (Gator 7'8") never pass through the model's
    own quoting. The result is what runs and what the bot shows."""
    params = params or []
    def one(m):
        n = int(m.group(1))
        if not 1 <= n <= len(params):
            raise AskError(f"${n} has no value in params (there are {len(params)}): give the name it "
                           f"stands for as item {n} of \"params\" next to that \"sql\", e.g. "
                           f"\"params\": [\"F4 125XS\"] for $1.")
        return sql_str(params[n - 1])
    return re.sub(r"\$(\d+)\b", one, sql or "")


# --- the model --------------------------------------------------------------

PLAN_SCHEMA = {
    "type": "object",
    "properties": {
        "kind": {"type": "string", "enum": ["query", "edit", "unclear"]},
        "sql": {"type": "string"},
        "params": {"type": "array", "items": {"type": "string"}},
        "set": {"type": "object"},
        "count": {"type": ["integer", "null"]},
        "steps": {"type": "array", "items": {"type": "object", "properties": {
            "sql": {"type": "string"}, "set": {"type": "object"},
            "params": {"type": "array", "items": {"type": "string"}},
            "count": {"type": ["integer", "null"]}}, "required": ["sql", "params", "set", "count"]}},
        "say": {"type": "string"},
    },
    "required": ["kind"],
}


def chat(url, model, messages, schema=None, timeout=180):
    """The model's reply to messages, from Ollama's /api/chat at url."""
    body = {"model": model, "messages": messages, "stream": False,
            "options": {"temperature": 0}}
    if schema:
        body["format"] = schema
    req = urllib.request.Request(url.rstrip("/") + "/api/chat", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.load(resp)["message"]["content"]


def plan(url, model, question, context, parquet, tries=3):
    """(plan, rows): the model's JSON plan for question (see SYSTEM, which
    context fills) and the rows its SQL gives over parquet's runs (None for
    "unclear"). An edit's plan has steps, each with its rows. SQL that
    fails, or an edit that looks wrong (see edit_trouble), goes back to the
    model with the error, up to tries times in all."""
    msgs = [{"role": "system", "content": SYSTEM.format(**{"columns": RUN_COLUMNS, "gear": "",
                                                           "kinds_set": "", "tail_note": "", **context})},
            {"role": "user", "content": question}]
    log(f"ask ({model}): {question}")
    for attempt in range(tries):
        out = chat(url, model, msgs, PLAN_SCHEMA)
        log(f"ask try {attempt + 1}: {out}")
        try:
            p = json.loads(out)
        except json.JSONDecodeError:
            raise AskError(f"the model didn't answer in JSON: {out[:200]}")
        if p.get("kind") not in ("query", "edit"):
            nudge = clear_enough(question) if p.get("kind") == "unclear" else None
            if not nudge or attempt == tries - 1:
                return p, None
            log(f"ask sent back: {nudge}")
            msgs += [{"role": "assistant", "content": out}, {"role": "user", "content": nudge}]
            continue
        try:
            if p["kind"] == "query":
                if not p.get("sql"):
                    raise AskError("the model gave no SQL")
                p["sql"] = bind(p["sql"], p.get("params"))
                return p, sandboxed(parquet, p["sql"])
            p["steps"] = p.get("steps") or [{k: p.get(k) for k in ("sql", "params", "set", "count")}]
            for st in p["steps"]:
                if not st.get("params") and p.get("params"):  # given once for every step
                    st["params"] = p["params"]
                if not st.get("sql"):
                    raise AskError("the model gave no SQL")
                st["sql"] = bind(st["sql"], st.get("params"))
                try:
                    st["rows"] = sandboxed(parquet, st["sql"])
                except AskError as e:
                    hint = ("\nPut names in params as $1, $2, ... instead of quoting them."
                            if "string literal" in str(e) else "")
                    raise AskError(f"That SQL failed in DuckDB:\n{e}\n{st['sql']}{hint}")
            trouble = edit_trouble(question, p["steps"])
            if trouble:
                raise AskError(trouble)
            return p, [r for st in p["steps"] for r in st["rows"]]
        except AskError as e:
            log(f"ask sent back: {e}")
            if attempt == tries - 1:
                raise AskError(f"{e}\n(after {tries} tries) {p.get('sql') or ''}".rstrip())
            msgs += [{"role": "assistant", "content": out},
                     {"role": "user", "content": f"{e}\nFix it (DuckDB SQL only) and answer in the same JSON."}]


def clear_enough(question):
    """What to tell a model that asked back about question when SYSTEM
    already says how to read it, else None."""
    if re.search(r"\b(before|after|since|until|till|once) I (got|bought|switched|started)\b", question, re.I):
        return ("Don't ask: \"before/since I got X\" means runs before (or from) the date of the "
                "rider's first run with X, as the instructions say: date < (select min(date) from runs "
                "where rider = ... and <the gear column holding X> = $1). Answer with an edit or a query.")
    if re.search(r"\b(were|was) (all )?(on|with) (the|a|my)\b", question, re.I):
        return ("Don't ask: a message saying what runs were on is an edit setting that gear on "
                "those runs. Answer with an edit.")
    return None


def edit_trouble(question, steps):
    """Why an edit's steps (with rows) look wrong for question, or None."""
    says = lambda w: re.search(rf"\b{w}s?\b", question, re.I)
    one = re.search(r"\b(a|that|the|this|one) (run|session|day)\b", question, re.I) and not says("all")
    for i, st in enumerate(steps, 1):
        sets = st.get("set") or {}
        if "board" in sets and "foil" not in sets and says("foil") and not says("board"):
            return (f"Step {i} sets board to {sets['board']!r}, but the message is about a foil: "
                    "set foil instead.")
        if "foil" in sets and "tail" not in sets and says("tail"):
            return (f"Step {i} sets foil to {sets['foil']!r}, but the message is about a tail: "
                    "set tail to the tail it names, and set foil only if it names a new foil too.")
        if not st["rows"]:
            return (f"Step {i} picks no runs. Check its dates and conditions against what the "
                    "message says, or ask the rider (kind unclear) if it's not clear.")
        want = st.get("count") or (1 if one and len(steps) == 1 else None)
        if want and want != len(st["rows"]):
            return (f"Step {i} picks {len(st['rows'])} runs, but the message means {want}. Use every "
                    "condition it gives, or ask the rider (kind unclear) which.")
        if (re.search(r"\btogether\b|\band I\b|\bwith (me|her|him)\b", question, re.I)
                and not re.search(r"\btogether\b|\bwith_riders\b", st["sql"], re.I)):
            return (f"Step {i} doesn't use with_riders or together, but the message is about runs "
                    "done together.")
    seen = set()
    for i, st in enumerate(steps, 1):
        ids = {r.get("id") for r in st["rows"]}
        if ids & seen:
            return f"Step {i} picks runs an earlier step already picks; make the steps pick different runs."
        seen |= ids
    return None


def answer(url, model, question, sql, rows):
    return chat(url, model, [{"role": "user", "content": ANSWER.format(
        question=question, sql=sql, rows=json.dumps(rows[:20], default=str))}]).strip()


# --- the sandbox ------------------------------------------------------------

def one_select(sql):
    """sql as a single SELECT (or WITH ... SELECT) statement, else AskError."""
    # DuckDB strings have no backslash escapes; models write 'O\'ahu' anyway.
    s = sql.strip().rstrip(";").strip().replace("\\'", "''")
    if ";" in s:
        raise AskError("only one statement, please")
    if not re.match(r"(?is)^(select|with|from)\b", s):
        raise AskError("only a SELECT can read runs")
    return s


def snapshot(db_dir, riders, path, duckdb="duckdb"):
    """Copy riders' runs, and which of them went together, out of the
    database into the directory path (runs.parquet, together.parquet).

    Through quack every statement runs on the database's host, so a COPY TO
    would write that host's disk. The CLI's .output writes here instead,
    so the rows come back as CSV, and a local duckdb (no database) turns them
    into the Parquet files sandboxed() reads."""
    who = ", ".join(map(sql_str, riders))
    script = "use dwp;\n.mode csv\n.headers on\n.nullvalue ''\n"
    for q, name in ((SNAPSHOT_SQL, "runs"), (TOGETHER_SQL, "together"), (GEAR_SQL, "gear"),
                    (KINDS_SQL, "kinds")):
        script += f'.output "{os.path.join(path, name)}.csv"\n{q.format(riders=who)};\n'
    script += ".output\n"
    r = subprocess.run(["duckdb", "-bail", "--init", "quack-init.sql"], cwd=db_dir, input=script,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if r.returncode != 0:
        raise AskError(f"couldn't read the runs: {r.stdout.strip()[-300:]}")
    local = "".join(
        f"copy (from read_csv({sql_str(os.path.join(path, name + '.csv'))}, header = true,"
        f" nullstr = '', types = {{{types}}}))"
        f" to {sql_str(os.path.join(path, name + '.parquet'))} (format parquet);\n"
        for name, types in (("runs", "'id': 'VARCHAR'"), ("together", "'id': 'VARCHAR', 'other_id': 'VARCHAR'"),
                            ("gear", "'id': 'VARCHAR', 'kind': 'VARCHAR', 'name': 'VARCHAR'"),
                            ("kinds", "'kind': 'VARCHAR', 'name': 'VARCHAR'")))
    r = subprocess.run([duckdb, "-bail", "-init", os.devnull, "-c", local],
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if r.returncode != 0:
        raise AskError(f"couldn't save the runs: {r.stdout.strip()[-300:]}")


def kinds(path):
    """[(kind, name)]: the gear kinds besides foil and board (tail, wing,
    ...) that snapshot path's runs get a column for, by gear_kinds rank."""
    import csv
    try:
        with open(os.path.join(path, "kinds.csv"), newline="") as f:
            rows = list(csv.DictReader(f))
    except FileNotFoundError:
        return []
    taken = set(re.findall(r"(\w+) \w+", RUN_COLUMNS)) | {"with_riders"}
    return [(r["kind"], r["name"] or r["kind"]) for r in rows
            if re.fullmatch(r"[a-z][a-z0-9_]*", r["kind"] or "") and r["kind"] not in taken]


# MySQL's FIELD(x, a, b, ...): x's 1-based place among up to 12 values (0
# if absent), which models reach for to order weekdays and months.
FIELD_MACRO = ("create macro field(x, " + ", ".join(f"v{i} := null" for i in range(12))
               + ") as coalesce(list_position([" + ", ".join(f"v{i}" for i in range(12))
               + "], x), 0);")


def sandboxed(path, sql, duckdb="duckdb"):
    """Rows of sql over tables runs and together (from snapshot's path), in
    a fresh in-memory duckdb that can read no other file once they're loaded."""
    gear = os.path.join(path, "gear.parquet")
    cols = "".join(f", (select any_value(g.name) from gear g where g.id = r.id and g.kind = '{k}') as {k}"
                   for k, _ in kinds(path))
    script = (f"create table together as from read_parquet({sql_str(os.path.join(path, 'together.parquet'))});\n"
              + (f"create table gear as from read_parquet({sql_str(gear)});\n" if os.path.exists(gear) else
                 "create table gear(id varchar, kind varchar, name varchar);\n")
              + f"create table runs as select r.*, coalesce((select list(distinct t.other_rider order by t.other_rider)"
              f" from together t where t.rider = r.rider and t.id = r.id), []::varchar[]) as with_riders{cols}"
              f" from read_parquet({sql_str(os.path.join(path, 'runs.parquet'))}) r;\n"
              f"{FIELD_MACRO}\n"
              "set enable_external_access = false;\n"
              "set lock_configuration = true;\n"
              f"{one_select(sql)};\n")
    r = subprocess.run([duckdb, "-init", os.devnull, "-json", "-c", script],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=60)
    if r.returncode != 0:
        raise AskError((r.stderr or r.stdout).strip()[-300:])
    out = r.stdout.strip()
    try:
        return json.loads(out[out.rfind("\n[") + 1:] if "\n[" in out else out or "[]")
    except json.JSONDecodeError:
        raise AskError(f"couldn't read the rows: {out[:200]}")


# --- changes ----------------------------------------------------------------

def check_set(fields, resolve_gear, gear_kinds=()):
    """(fields with each piece of gear (foil, board and gear_kinds: tail,
    wing, ...) matched to a known one, the kinds whose value is new), else
    AskError. resolve_gear(kind, name) → (name, why); gear nothing matches
    (why starts "no ") is taken as a new one under the name given, which
    the preview says."""
    if not fields:
        raise AskError("the change sets nothing")
    out, new = {}, set()
    for k, v in fields.items():
        if k not in EDITABLE and k not in gear_kinds:
            raise AskError(f"{k} can't be changed here")
        if v is None or isinstance(v, (dict, list)):
            raise AskError(f"{k} needs a value")
        v = str(v).strip()
        if EDITABLE.get(k) and v not in EDITABLE[k]:
            raise AskError(f"{k} must be one of {', '.join(sorted(EDITABLE[k]))}")
        if k not in PLAIN:
            got, why = resolve_gear(k, v)
            if why and why.startswith("no ") and v:
                new.add(k)
            elif why:
                raise AskError(why)
            else:
                v = got
        out[k] = v
    return out, new


def apply_sql(rider, changes, request):
    """One transaction setting, for each (ids, fields) in changes,
    fields on rider's runs ids. The gear fields (foil, board, tail, ...)
    go through the gear tables (dwp #99): each is resolved to a gear row and
    the run links to it; PLAIN ones are dwlist columns. request is unused."""
    parts = []
    for ids, fields in changes:
        plain = {k: v for k, v in fields.items() if k in PLAIN}
        if plain:
            parts.append(
                f"update dwlist set {', '.join(f'{k} = {sql_str(v)}' for k, v in plain.items())} "
                f"where rider = {sql_str(rider)} and id::varchar in "
                f"({', '.join(sql_str(i) for i in ids)}); ")
        for kind, value in fields.items():
            if kind not in PLAIN:
                parts.append(gear_sql_runs(ids, kind, value, rider))
    return f"use dwp; begin; {''.join(parts)}commit;"


def answered_runs(path, rows, me=None, most=5):
    """The runs (from snapshot path) that answer rows names, for links: by
    their ids, or, when the model left the id out, by each row's date (and
    rider and beaches, where given) when that finds just one run, or just
    one of me's."""
    ids = [r["id"] for r in rows if isinstance(r.get("id"), str)
           and re.fullmatch(r"[0-9a-f-]{36}", r["id"])]
    if not ids and len(rows) <= most:
        for r in rows:
            if not re.fullmatch(r"\d{4}-\d\d-\d\d", str(r.get("date", ""))[:10]):
                continue
            where = [f"date = {sql_str(str(r['date'])[:10])}"] + [
                f"{k} = {sql_str(r[k])}" for k in ("rider", "start_beach", "end_beach")
                if isinstance(r.get(k), str)]
            hit = sandboxed(path, "select id, rider from runs where " + " and ".join(where))
            if len(hit) > 1:
                hit = [h for h in hit if h["rider"] == me]
            if len(hit) == 1:
                ids.append(hit[0]["id"])
    if not ids:
        return []
    return sandboxed(path, "select * from runs where id in ("
                     + ", ".join(map(sql_str, ids[:most])) + ") order by date, time")


def link(path, r, together=False):
    """(line, url) linking run r: to together.html with the runs that went
    with it, when together and there are some, else to its run page."""
    url = f"https://{r['rider']}.downwind.pro/"
    others = sandboxed(path, f"select other_rider, other_id from together where id = {sql_str(r['id'])}"
                             " order by other_rider") if together else []
    if others:
        runs = ",".join([f"{r['rider']}:{r['id']}"] + [f"{o['other_rider']}:{o['other_id']}" for o in others])
        return (f"{run_line(r)} with {' and '.join(o['other_rider'] for o in others)}",
                f"{url}together.html?runs={runs}")
    return run_line(r), f"{url}run.html?id={r['id']}"


def cell(v):
    """A result value for a table: floats to one decimal, times to the minute."""
    if isinstance(v, float):
        return f"{v:.1f}"
    if v is None:
        return ""
    v = str(v)
    return v[:5] if re.fullmatch(r"\d\d:\d\d:\d\d(\.\d+)?", v) else v


def table(rows, most=10):
    """(text, html) of the first most rows as a table (ids left out), or
    None for a single row, which the answer already says."""
    if len(rows) < 2:
        return None
    cols = [c for c in rows[0] if c not in ("id", "other_id")]
    if not cols:
        return None
    body = [[cell(r.get(c)) for c in cols] for r in rows[:most]]
    more = f"… {len(rows) - most} more rows" if len(rows) > most else ""
    w = [max(len(c), *(len(b[i]) for b in body)) for i, c in enumerate(cols)]
    text = "\n".join(["  ".join(c.ljust(w[i]) for i, c in enumerate(cols)),
                      *("  ".join(v.ljust(w[i]) for i, v in enumerate(b)) for b in body)]
                     + ([more] if more else []))
    esc = lambda x: x.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
    html = ("<table><tr>" + "".join(f"<th>{esc(c)}</th>" for c in cols) + "</tr>"
            + "".join("<tr>" + "".join(f"<td>{esc(v)}</td>" for v in b) + "</tr>" for b in body)
            + "</table>" + (f"<i>{esc(more)}</i>" if more else ""))
    return text, html


def run_line(r):
    """A run in a line: 2025-10-03 07:12 Maliko → Kanaha 12.3 km."""
    km = r.get("distance_km")
    return (f"{str(r['date'])[:10]} {str(r.get('time') or '')[:5]} "
            f"{r.get('start_beach') or '?'} → {r.get('end_beach') or '?'}"
            + (f" {km:.1f} km" if isinstance(km, (int, float)) else ""))


def context(path, me, riders, beaches):
    """What SYSTEM needs besides the columns, for snapshot path."""
    from datetime import datetime
    from zoneinfo import ZoneInfo
    distinct = lambda col: ", ".join(r["v"] for r in sandboxed(
        path, f"select distinct {col} as v from runs where {col} is not null order by 1"))
    ks = kinds(path)

    def dated(col):
        """col's values, each with me's first and last run dates on it."""
        return ", ".join(r["v"] + (f" ({me}'s first {r['a']}, last {r['b']})" if r["a"] else "")
                         for r in sandboxed(path, f"select {col} as v, min(date) filter (where rider = "
                                                  f"{sql_str(me)})::varchar as a, max(date) filter (where rider = "
                                                  f"{sql_str(me)})::varchar as b from runs where {col} is not null "
                                                  f"group by 1 order by a nulls last, 1"))
    gear = "".join(f" {name}s: {dated(k) or 'none yet'}." for k, name in ks)
    return {"me": me, "riders": " and ".join(riders),
            "columns": RUN_COLUMNS + "".join(f", {k} varchar" for k, _ in ks),
            "gear": gear, "kinds_set": "".join(f", {k}" for k, _ in ks),
            "tail_note": (" tail is the foil's tail (stabilizer, e.g. F4 125XS); a message"
                          " about a tail sets tail, never foil." if any(k == "tail" for k, _ in ks) else ""),
            "today": f"{datetime.now(ZoneInfo('Pacific/Honolulu')):%A %Y-%m-%d}",
            "beaches": ", ".join(beaches), "foils": distinct("foil"), "boards": distinct("board"),
            "regions": distinct("region"), "islands": ", ".join(n for n, *_ in ISLANDS)}


def main():
    """Try a question against the database without the bot, writing nothing:
    bot/ask.py [--model M] [--ollama URL] walter 'the 2 runs with an unknown foil were the ART 999'
    bot/ask.py dustin,walter 'when did walter and I first go together?' (the first rider asks)"""
    import argparse
    import tempfile
    ap = argparse.ArgumentParser(description=main.__doc__)
    ap.add_argument("--ollama", default="http://localhost:11434")
    ap.add_argument("--model", default="qwen4:latest")
    ap.add_argument("riders")
    ap.add_argument("question", nargs="+")
    a = ap.parse_args()
    db = os.environ.get("DWP_DB") or os.path.expanduser("~/.config/duckq/dwp")
    question, riders = " ".join(a.question), a.riders.split(",")
    with tempfile.TemporaryDirectory() as tmp:
        snapshot(db, riders, tmp)
        beaches = [r["v"] for r in sandboxed(
            tmp, "select distinct start_beach as v from runs union select end_beach from runs")
            if r["v"] is not None]
        p, rows = plan(a.ollama, a.model, question, context(tmp, riders[0], riders, beaches), tmp)
        print(json.dumps(p, indent=2))
        if rows is not None:
            print(json.dumps(rows[:20], indent=2, default=str))
            if p["kind"] == "query":
                print(answer(a.ollama, a.model, question, p["sql"], rows))


if __name__ == "__main__":
    main()
