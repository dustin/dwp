# Shared test cases (dwp #151)

Rules the site, publish and the apps each implement get one set of cases
here, as JSON, and every copy runs all of them:

| File | Rule | Runs in |
|---|---|---|
| foil-islands.json | up/down (on foil): 11 km/h, slow spells under 15 s between ups bridged, paddle up = 30 s over 11 km/h | db/test_sql.py (run-stats.sql), web/tests/shared-cases-test.mjs (timeline.js), DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (FoilIslands) |
| best-km.json | best km (#246): for each point the span back to the latest point 1000 m before it, distance over time, fastest wins; a span with a GPS jump in it (a step over 50 m + 30 m/s of its time) doesn't count | db/test_sql.py (run-stats.sql), web/tests/shared-cases-test.mjs (fastest-km.js); the apps' ImportStats.bestKm and the publish speed map use the same rule |
| wind-at.json | the station wind at a moment: interpolated between readings, nothing across a gap over 30 min, direction the short way round, a reading held past either end is approx beyond 5 min | web/tests/shared-cases-test.mjs (wind-at.js windAt), SharedCasesTests.swift and SharedCasesTest.kt (StationWind.at) |
| beach-land.json | land, water or shore (25 m) at a beach for the stop-recording question, from runs/beach-land.json | db/test_publish_app.py (beach_land.classify; also checks the data is what build makes), SharedCasesTests.swift and SharedCasesTest.kt (BeachLand.place) |
| land-distance.json | meters to the nearest coast of any island ring (planar, 111320 × cos lat by 110540 m per degree), 0 inside; the apps also give the bearing to that coast point | web/tests/shared-cases-test.mjs (land-distance.js landDistance; also checks the apps' islands.json is the site's), SharedCasesTests.swift and SharedCasesTest.kt (Land.nearest) |
| run-filters.json | the Runs tab's facets, search and option counts | SharedCasesTests.swift and SharedCasesTest.kt (RunFilter) |
| destination-override.json | private destination overrides (#136): a viewer's pick for one rider's session (kept a day) replaces the destination; ETA from the trail as dwp-api works it out (30 s window, 15 s minimum, minutes only closing over 0.3 m/s; km 2 places, km/h 1) | web/tests/shared-cases-test.mjs (dest-override.js), DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (DestinationOverrides) |
| tide-curve.json | tide height between NOAA's highs and lows (half-cosine), when it crosses a level, spans at or above it; and the tides page's spots and stations (#109) | web/tests/shared-cases-test.mjs (tides.js), DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (TideCurve, TideSpot) |
| route-guide.json | route guidance (#160, #163): on, near (100 m) or off a route's corridor, which edge, how far, across position, along, the way back; whether a run picks a route up (2 km from its start area, heading within 60° of the finish) | db/test_route.py (route_geom.guide, picks_up), DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (RouteGuide) |
| route-cues.json | what route guidance says as fixes come in (#163, #210): pick up when moving (1.5 m/s), warn, off (again every 10 s), keep going while closing on the course fast enough (back within 10 min), back 20 m clear of the warning, finish, drop over 5 km off, rough fixes (25 m) silent, no two cues within 10 s | DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (RouteTracker) |
| escort-hints.json | escort hints (#164): which hints are for a rider (trusted escorts only; to them, or to all the escort is with), what fills the screen (10 s when new, a hazard within 200 m), arrows to a place or the escort until within 50 m, 10 min each | DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (HintTracker) |
| speech-queue.json | one voice for every cue (#207): a cue at least as urgent as the one playing cuts it off, a less urgent one waits for it (if still fresh), a reminder to look is dropped | DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (SpeechQueue) |
| pin-edits.json | pins on the phone's run page (#192): the pin:<id> edit each change sends (notes trimmed, an icon is one emoji with 📍 as none, a recorded pin snaps to a reading's time, an added pin takes the time of the reading nearest its place) and the pins shown with unsettled edits on top | DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (PinEdits); icons also bot/test_edits.py (pin_icon) and web/tests/shared-cases-test.mjs (pin-icon.js) |
| edit-rows.json | the Edits list (#175): each edit's outcome in words (a pin conflict says the pin as it is: icon, title, time; deleted; gone), and a conflict a later edit of the same field of the same run took the place of says so and offers no "Use mine" | web/tests/shared-cases-test.mjs (edit-rows.js), DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (EditRow) |
| gear-stats.json | the foils and boards pages' numbers for a set of runs: sums, means, foil speed as distance over time on foil, bests skip runs without the number, heart rates of 0 are none, a run without on-foil numbers has no % on foil | web/tests/shared-cases-test.mjs (gear-stats.js statsOf, which summary.json uses), DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (GearStats.of, gearStatsOf: the phone gear pages with some foils or boards unticked) |
| run-habits.json | what a run starts as at a start beach (2026-12-29): the rider's usual there (two thirds of their latest 20 runs from it, by activity and downwind), else the newer of the last start-screen pick there and the newest run from there | DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (RunHabits) |
| whos-ahead.json | who's ahead with runs on one clock (rode together, or compared from each start): place between points, progress projected onto the first run's start-to-finish line, distance covered on a loop (line under 1 km), leader and margin; real runs from runs/points, made by web/tests/make-whos-ahead.mjs | web/tests/shared-cases-test.mjs (whos-ahead.js, used by compare and together pages), DwpFeedTests/SharedCasesTests.swift and shared SharedCasesTest.kt (RunsOnOneClock, used by the apps' Compare) |
| units.json | display units (#255): the viewer's choices and defaults, conversions from stored knots, km/h, meters, °C and feet, and how wind, speed, distance, pace, temperature, height, clock and date read (Best km stays a kilometer) | web/tests/shared-cases-test.mjs (units.js, which formatters.js reads); the apps' Units next |

`runs/` (dwp #176) is real runs rather than hand-made cases, in layers as
the server processes them:

- `runs/gpx/<dwid>.gpx.gz`, a run's original GPX where the archive has it,
  and `runs/filtered/<dwid>.csv.gz`, what gpx_filter.py makes of it (the
  columns import.sql takes): what GpxFilter.kt and GpxFilter.swift match.
- `runs/filter-cases.json` (dwp #211) lists GPX files only for the filter,
  with no run behind them: `runs/filter-cases/<name>.gpx.gz` and what
  gpx_filter.py makes of it, `<name>.csv.gz`. They're tracks from a rider's
  Strava export, some altered to have what the apps' own recordings don't
  (time zone offsets, gaps, GPS spikes, hdop, points out of order, split
  segments, no track at all). On 2026-12-25 GpxFilter.kt matched
  gpx_filter.py on every point of all 911 files of that export and of 300
  altered copies; these ten are the ones kept for CI.
- `runs/points/<dwid>.csv.gz`, a run's trackpoints as dws holds them, with
  each point's nearest land: what NearestLand.kt and NearestLand.swift
  match, on the coastline in `runs/rules.json.gz`.
- `runs/runs.json`, what the database computed from the points (stats,
  beaches, with the run's trims, dropped readings and synthesized points),
  with the beaches in `runs/rules.json.gz`: what ImportStats.kt and
  ImportStats.swift match.

`runs/rules.json.gz` is runs/run-rules.json as publish makes it for the
apps (dwp_publish.run_rules). The apps' checks are RunCorpusTest.kt and
RunCorpusTests.swift; `db/corpus.py` is the reference that does all of it
(db/test_corpus.py checks it still matches the database exactly).
`db/export-corpus` makes the corpus from the database; run it again after a
rule changes and restat, then `db/corpus.py expect`.

Until that rerun, runs.json has five runs where run-stats.sql was fixed
after the export (2026-12-24): c44d7458's foiling heart rate (kept from a
point its trim cut off; now null) and the on-foil numbers of 3a34409e,
6c2326aa, b7769e0e and 2e673cb4 (two points at one time, now taken in
distance order). Three runs whose dws `ts` was 10 hours off their `tsi`
in the database (019965b7, 019d375d, 019df124; 410 old Waterspeed runs in
all; fixed in the database 2026-12-24) are left out until the next export.

Course times (run-stats.sql only) and the rider home and course numbers
(publish's summary.json since #155) have one copy each, so they're tested
where they live.

Change a rule by changing its cases first; each runner also checks the
file's `rule` numbers against its own constants.
