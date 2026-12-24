"""Which db/migrate-*.sql a database still needs (dwp #153).

Deploys run migrations by hand before the code that needs them. One that
was missed used to show up as a bare SQL error in publish or import, or the
bot quietly skipping work. Each migration leaves something behind (a table,
a column, a view's column), so this looks for those in the database's own
catalog: no bookkeeping table to keep in step.

    missing(rows)  -> ["migrate-courses.sql", ...] from check_sql()'s rows
    message(names) -> the line to show

Add a line to REQUIRED with each new migration.
"""

# (migration, table or view, column or None): what the migration leaves.
REQUIRED = [
    ("migrate-activity.sql", "activity_kinds", None),
    ("migrate-activity.sql", "dwlist", "downwind"),
    ("migrate-gear.sql", "run_gear", None),
    ("migrate-gear-activities.sql", "gear_activities", None),
    ("migrate-tail.sql", "dwlist_resolved", "tail"),
    ("migrate-app-uploads.sql", "app_uploads", None),
    ("migrate-courses.sql", "beach_lines", None),
    ("migrate-courses.sql", "dwlist", "course_sec"),
    ("migrate-courses.sql", "dwlist_resolved", "course_sec"),
    ("migrate-matrix-imports.sql", "matrix_imports", None),
    ("migrate-track-source.sql", "riders", "track_source"),
    ("migrate-routes.sql", "routes", None),
    ("migrate-routes.sql", "route_edges", None),
    ("migrate-app-edits.sql", "app_edits", None),
]


def _str(s):
    return "'" + s.replace("'", "''") + "'"


def check_sql():
    """A select of (migration, tbl, col, present) for every REQUIRED line,
    against the current database (information_schema covers views too)."""
    rows = " union all ".join(
        f"select {_str(m)} as migration, {_str(t)} as tbl, {_str(c) if c else 'null'} as col"
        for m, t, c in REQUIRED)
    return f"""select r.migration, r.tbl, r.col,
  case when r.col is null
       then exists (select 1 from information_schema.tables t
                    where t.table_catalog = current_database() and t.table_name = r.tbl)
       else exists (select 1 from information_schema.columns c
                    where c.table_catalog = current_database() and c.table_name = r.tbl
                      and c.column_name = r.col) end as present
from ({rows}) r"""


def missing(rows):
    """The migrations check_sql()'s rows say haven't run, in REQUIRED order."""
    out = []
    for r in rows:
        if not r["present"] and r["migration"] not in out:
            out.append(r["migration"])
    return out


def message(names):
    return ("the database needs " + ", ".join(f"db/{n}" for n in names)
            + " (run each once, in that order: cd \"$DWP_DB\" && duckdb --init quack-init.sql < db/<file>)")
