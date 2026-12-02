# downwind.pro on the watch

A watchOS app and complications showing Kīhei and Maliko conditions from
`live/watch/*.json`, which `live/live-wind` writes on aws1 (see
`live/watch_feed.py`). The plan lives in the project's "downwind.pro on the
watch" doc.

- `DwpFeed/` is a Swift package. `DwpFeed` holds the feed models and client
  (Foundation only), and `DwpUI` holds the small SwiftUI parts the app and the
  complications share (class colors, wind dial, sparkline, badge).
- `App/` is the watch app. Each spot gets a page, best bet first. Swipe
  sideways between them and scroll down for tide, swell, Wailea water and
  the forecast. It refreshes on every return to the screen and every 30 s
  while there, and asks for a background refresh every 15 min from
  05:30 to 19:30 HST, which reloads the complications.
- `Shared/` holds the spot page and its store, used by both the watch app and
  the iPhone app (`Phone/`), which shows the same pages with a spot picker.
- `Widgets/` holds the complications. Kīhei and Maliko each come in circular,
  corner, rectangular and inline families. The arrow points downwind; the
  circular notch marks where the wind comes from.

A later recording mode can join this app, or ship as a second app on the
same package.

## Features (Apple Watch and Wear OS)

Both watch apps show the same things. This list is the one place they're
written down: when a feature changes in one app, change it in the other
(the Wear OS app is in `wear/`, see `wear/README.md`) and update the list.

- Opens on Today's pick (summary.json `pick`, the hub's Today's pick rule),
  shown only when it's for today in HST: the spot, its window, ~peak kn with
  degrees and class badge, a class strip of the pick spot's remaining hours,
  the other spot's window line, and its "as of" time. With no pick: "Dark,
  see you tomorrow" or "Nothing looks rideable today".
- Then one page per spot, Kīhei and Maliko, the pick's spot first; swipe
  between them, scroll (or turn the crown) for the rest.
- Current wind at the lead station (Kīhei; Hoʻokipa): average, gust and
  lull, a dial with the arrow pointing downwind, direction always in degrees
  plus compass point, the wind-class badge, and an hour's sparkline of
  10-minute averages.
- Every reading shows its age and HST time. Under 15 min is live, under an
  hour is greyed and says "Old reading", older is hidden.
- The app refreshes on every return to the screen and every 30 s while
  there, says "Updating…" or "Can't update", and dims a page that's
  catching up after being off screen.
- Run rating out of 10 and "best bet", or "Dark: no run rating".
- The second station (Wailea; Kanaha) on one line with its age.
- Kīhei: Wailea water from the cam (drift speed and direction, share of the
  moving water, whitecaps, "finish carries" or "against the run") and the
  latest vision read; over 3 h old isn't shown.
- Tide at Kaipukaihina (with the 1.5 ft enough-water line and when that
  changes) or Kaʻa: height now from the turns, rising or falling, next two
  turns.
- Maliko: swell at Pauwela and Waimea with top swells; offline buoys say
  since when.
- Forecast: today's hours to sunset as bars with direction in degrees, the
  rideable window and its peak, then the next 3 days with the afternoon,
  a class strip per daylight hour (first, 12:00 and last hour labeled), and
  that day's window; the typical forecast error.
- On the watch face, per spot: wind speed and direction in degrees (the
  small ones name the spot, MAL / KĪH, only in the picker's preview, so the
  face keeps big numbers; rectangular/long text start with it), dimmed
  or marked old past 15 min and blank past an hour. Apple Watch:
  circular, corner, rectangular, inline complications. Wear OS: ranged
  value, short text and long text complications, plus a tile per spot.
- Fresh data in the app reloads all complications. Background reloads run
  only 05:30–19:30 HST (wind every 15 min, the pick every 30); overnight
  they wait for 05:30. On Wear OS the complications don't fetch overnight
  and tiles wait for 05:30 unless opened.
- Tapping a complication opens its own page: a spot's wind goes to that
  spot, Today's pick to the pick page (Wear OS tiles too). Opening the app
  normally starts on the pick page.
- A "Today's pick" complication: spot (MAL / KĪH), window hours, peak kn,
  degrees and class, the other spot's line where there's room; blank once
  it's not today's. Apple Watch in all four families; Wear OS in ranged
  value, short text and long text, plus a Today's pick tile.
- Runs today (on each spot page and under Today's pick): everyone's counts
  from the feed's `people` (per start hour: going times, went, average
  rating), then my own say. "I'm going" picks a start in quarter hours
  (crown); before it I can change it or say not going, after it "Did you
  go?" (Went / Didn't), then "How was it?" 0–10. "I went" logs an
  unannounced run. Taps show at once and wait in an outbox until dwp-api
  stores them (`live/run_events.py`, `api.downwind.pro/v1/events`); no
  sign-in, each install signs with its own Ed25519 key. Logic and tests in
  `DwpFeed/Runs.swift`, sending in `Shared/Runs.swift`.

### Apple Watch only: recording runs

Plan: the project's "Run recording and live tracking plan" doc. Logic and
tests in `DwpFeed/Recording.swift` and `DwpFeed/RunScreen.swift`.

- Start run: opened over the conditions pages by the Action button
  (Settings → Action Button → Workout → Downwind Pro,
  `App/StartRunIntent.swift`), the Start run button at the bottom of
  Today's pick, or `downwindpro://run`; it's not one of the
  swipe pages. There's no spot to pick: it comes from GPS (Kīhei or Maliko within
  15 km, else none). Foil and board
  rows show only once the phone has sent the rider's gear, defaulting to
  the last used there; Live on or off. Nothing records until Start.
- Start turns Water Lock on at once. Recording is a HealthKit workout
  session (paddle sports, outdoor) with GPS at 1 Hz and heart rate; every
  fix and sample is appended to the run's journal (JSON lines in
  Application Support/journals/) and forced to storage every 5 s.
- The run pages are set up on the phone (You → Run screen):
  up to 5 pages, each a layout (one big, two, one big + two, four) with a
  field and units per slot. Fields: duration, clock, heart rate, 3 s
  speed, max 3 s speed over 5 min, top speed, distance, wind now (spot's
  lead station), live, GPS. km/h by default. Speeds skip poor-accuracy
  fixes and impossible jumps. Optional tap on each new 5-minute max.
- Stop: turn the crown to clear Water Lock (it blocks touches, so no
  swiping while locked), swipe right to the Stop page left of the run
  pages, and hold the ring 2 s. Unlocking alone changes nothing. Letting go early keeps recording; "Lock again" relocks.
  A run left 30 min without moving stops itself, ending at the last
  movement, and every run is trimmed to its last movement plus 30 s.
- Crash: watchOS relaunches the app with the workout and the same journal
  carries on. If the workout is gone too (reboot, dead battery), the next
  launch saves the journal as the run.
- Live: every 10 s the points since the server's `last` go to
  `POST /v1/live` (signed, ≤900 points a batch, GPS speed in m/s, heart
  rate), oldest first after a gap; the last batch says `ended`.
  `App/LiveSender.swift`.
- At Stop the run is saved to Health with its route, and becomes a GPX
  (heart rate as Garmin TrackPointExtension) uploaded with
  `source: watch/<version>` and `trial: true` (kept on the server for
  comparison, not imported) until the side-by-side runs pass. It goes
  straight from the watch (background URL session) and to the phone,
  which lists it with its uploads, saves it to iCloud Drive/Downwind
  Pro/Runs/ and sends it too if the server doesn't have it; same id, one
  upload. Journal and GPX stay on the watch 7 days after the server has
  the run. `App/RunUploads.swift`, `Phone/Uploads.swift`.

### Apple Watch only: who's out

- The page after Today's pick (`downwindpro://out`): everyone recording
  live now, like Find My's people list. Nearest first. Each row has an
  arrow pointing at them from here, turned with the watch's compass
  (north-up with an N when there's none), the distance, and where they
  are with their speed, e.g. "passing Ka'a · 24 km/h". A run that ended in
  the last 30 min stays, dimmed. Your own rider is left out. Tap a rider
  for a big arrow and distance, "passing Ka'a, toward Kahului Harbor",
  speed, heart rate, minutes out and the last point's age.
- Data: dwp-api `GET /v1/live?after=T` every 10 s while the page is on
  screen (everything first, then only newer points), last poll cached.
  Place names are the beaches in `db/beaches.kml`; after changing the KML,
  run `watch/beaches-json` to refresh `DwpFeed/.../Resources/beaches.json`.
  Logic and tests in `DwpFeed/WhosOut.swift`, polling in `Shared/WhosOut.swift`,
  the watch page in `App/WhosOutPage.swift`, the phone's in `Phone/RunScreens.swift`.

### iPhone only

- The person button opens "You": the device's name and link status, basic
  stats from the rider's runs.csv with a link to their site, then
  the last 10 uploads with their state (waiting to send, waiting to import,
  importing, imported with the bot's report, failed with why).
- GPX upload: share a .gpx to the app ("Open in Downwind Pro"). Pick the
  foil and board (the linked rider's gear from their runs.csv, most recently
  used first and the default; "New…" for one never ridden) and upload. It's
  accepted on the phone at once; sending, the import and the report happen
  later on their own (`live/app_uploads.py`, the bot's `phone_uploads.py`),
  and a notification says when it's imported or failed. A failed one can
  be tried again with other picks. Logic and tests in `DwpFeed/Uploads.swift`,
  sending in `Phone/Uploads.swift`.
- Recording (toolbar ● button): foil, board, Share live, Start. GPS keeps
  going with the screen locked (`CLLocationUpdate.liveUpdates` under a
  background activity session); the same journal, live sending
  (`Shared/LiveSender.swift`) and upload path as the watch, source
  `phone/<version>`, trial for now. No heart rate. Run pages are the same
  setup as the watch's, bigger; Hold to stop. `Phone/Recorder.swift`,
  `Phone/RunScreens.swift`.
- Recording on both: while the watch records it tells the phone (Pairing).
  The phone then leaves live to the watch, and its own run waits (held)
  for the watch's run, which goes instead (the phone's is kept as a backup
  and in iCloud Drive as "… phone.gpx"). If no watch run comes within 3 h,
  the phone's goes.
- Out now (toolbar people button, and on the run screen): the watch's list,
  arrows turned by the phone's compass.

## Build and install

The usual way onto the watch is TestFlight (below): run `watch/release`.

To work on it in Xcode or the simulator:

```sh
(cd watch/DwpFeed && swift test)   # decode tests against sample feed files
watch/gen                          # generates the project, team from watch/TEAM
open watch/DwpWatch.xcodeproj
```

Pick the DwpWatch scheme and a watch simulator, then Run. The team ID only
lives in `watch/TEAM`; nothing else needs it.

To add a complication, long-press the watch face, choose Edit, and look
under "Downwind Pro".

## Notes

- Your name (Apple Watch and Wear OS: the last page; phone: a toolbar
  sheet): type a rider name and Save. It's saved at once and goes to
  dwp-api as `claim` with the next send (or one eventless send); the status
  reads "Asking to be …", "waiting for approval" (pending), "You're …"
  (linked, a room admin's !link) or the refusal's why. Shows the device id
  (first 8 of sha256 of the public key) that the bot's !people lists.
- The app and the widget extension each fetch for themselves. There is no
  App Group, so there's nothing extra to provision.
- Staleness follows the hub's rule. Readings under 15 min old are live,
  under an hour they show greyed, and older ones are hidden.
- The class and forecast blend come from the server. If `wind-quality.json`
  or `wind-forecast.json` change, the watch picks it up with no rebuild.

## Recording: one-time setup

- HealthKit (watch) and iCloud Documents (phone, container
  `iCloud.pro.downwind.app`) are in `project.yml` as entitlements.
  Automatic signing should register both; if the archive complains, add
  them once under Signing & Capabilities in Xcode (iCloud → iCloud
  Documents → container `iCloud.pro.downwind.app`).
- The first Start asks for Health and location on the watch.
- To test the recorder without water: run DwpWatch in a watch simulator
  and pick Features → Location → a GPX of a real run (Xcode's Debug →
  Simulate Location also takes a .gpx).

## TestFlight

Needs the paid Apple Developer Program, and an Apple account signed in to
Xcode (Settings → Accounts).

Already done: the team ID (N6X26WACUN) is in `watch/TEAM`, and the app
exists in App Store Connect as `pro.downwind.app`.

1. Run `watch/release`. It regenerates the project, archives the iPhone app
   with the watch app inside, gives it a fresh build number and uploads it to
   TestFlight, for internal testers and (after Beta App Review) external ones.
2. The first time, add yourself as an internal tester under TestFlight in App
   Store Connect. Install from the TestFlight app on the iPhone, and the watch
   app installs from TestFlight on the watch.
