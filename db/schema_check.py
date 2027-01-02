"""Which db/migrate-*.sql a database still needs (dwp #153).

Deploys run migrations by hand before the code that needs them. One that
was missed used to show up as a bare SQL error in publish or import, or the
bot quietly skipping work. Each migration leaves something behind (a table,
a column, a view's column), so this looks for those in the database's own
catalog: no bookkeeping table to keep in step.

    missing(rows)  -> ["migrate-courses.sql", ...] from check_sql()'s rows
    message(names) -> the line to show

Add a line to REQUIRED with each new migration, and take the migration and
its lines out once it has run everywhere.
"""

# (migration, table or view, column or None): what the migration leaves.
REQUIRED = [
    # e.g. ("migrate-courses.sql", "beach_lines", None),
    ("migrate-pin-edits.sql", "pin_edits", None),
    ("migrate-pin-edits.sql", "run_pins_shown", None),
    ("migrate-pin-edits.sql", "pin_edits", "icon"),
    ("migrate-pin-edits.sql", "run_pins_shown", "icon"),
    ("migrate-pin-edits.sql", "pin_edits", "description"),
    ("migrate-pin-edits.sql", "run_pins_shown", "description"),
    ("migrate-pin-edits.sql", "pin_edits", "on_track"),
    ("migrate-pin-edits.sql", "run_pins_shown", "on_track"),
    ("migrate-ocean-current.sql", "ocean_current", None),
    ("migrate-ocean-current.sql", "run_current", None),
    ("migrate-ocean-current.sql", "run_current_minutes", None),
    ("migrate-ocean-current.sql", "current_forecast", None),
    ("migrate-ocean-current.sql", "run_current_minutes", "u_kn"),
    ("migrate-ocean-current.sql", "run_current_grid", None),
    ("migrate-notification-filters.sql", "crew_members", "runs"),
    ("migrate-notification-filters.sql", "crew_members", "activities"),
    ("migrate-notification-filters.sql", "push_devices", "runs"),
    ("migrate-notification-filters.sql", "push_devices", "activities"),
    ("migrate-notification-filters.sql", "push_devices", "unregistered_runs"),
    ("migrate-notification-filters.sql", "push_devices", "unregistered_activities"),
    ("migrate-notification-filters.sql", "live_sessions", "activity"),
    ("migrate-notification-filters.sql", "push_devices", "conditions_kihei"),
    ("migrate-notification-filters.sql", "push_devices", "conditions_ns"),
    ("migrate-display-units.sql", "app_display_units", None),
    ("migrate-motion.sql", "motion_captures", None),
    ("migrate-motion.sql", "motion_samples", None),
]


def _str(s):
    return "'" + s.replace("'", "''") + "'"


def check_sql():
    """A select of (migration, tbl, col, present) for every REQUIRED line,
    against the current database (information_schema covers views too)."""
    if not REQUIRED:  # nothing to look for: an empty result, not "from ()"
        return "select null as migration, null as tbl, null as col, true as present where false"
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
