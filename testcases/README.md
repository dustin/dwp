# Shared test cases (dwp #151)

Rules the site, publish and the apps each implement get one set of cases
here, as JSON, and every copy runs all of them:

| File | Rule | Runs in |
|---|---|---|
| foil-islands.json | up/down (on foil): 11 km/h, slow spells under 15 s between ups bridged, paddle up = 30 s over 11 km/h | db/test_sql.py (run-stats.sql), web/tests/shared-cases-test.mjs (timeline.js), DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (FoilIslands) |

Change a rule by changing its cases first; each runner also checks the
file's `rule` numbers against its own constants.
