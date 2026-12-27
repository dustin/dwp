# downwind.pro on Apple Watch and iPhone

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
(the Wear OS app is in `apps/android/wear`, see its README) and update the list.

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
  there. A small spinner (updating) or warning sign (can't update) sits at
  the top (left on iPhone, right on the watch), so the page never moves for it, and a page that's
  catching up after being off screen dims.
- Surf alerts (NWS High Surf Advisory / Warning, the feed's `alerts`) in
  force for the spot, one line each at the top of its page and under
  Today's pick for the pick's spot: "⚠ High Surf Advisory · north facing
  shores · until 18:00", red for a warning, orange for an advisory.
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
  stores them (dwp-api, `api/`, `api.downwind.pro/app/events`); no
  sign-in, each install signs with its own Ed25519 key. Logic and tests in
  `DwpFeed/Runs.swift`, sending in `Shared/Runs.swift`.

### Recording runs (Apple Watch and Wear OS)

Plan: the project's "Run recording and live tracking plan" doc. Logic and
tests in `DwpFeed/Recording.swift` and `DwpFeed/RunScreen.swift`; Wear OS
mirrors them in `apps/android/shared/.../feed/Recording.kt` and `RunScreen.kt` with the
same tests, and the same journal lines.

- Start run: the Start run button at the bottom of Today's pick; it's not
  one of the swipe pages. Apple Watch also: the Action button
  (Settings → Action Button → Workout → Downwind Pro,
  `App/StartRunIntent.swift`) or `downwindpro://run`. There's no spot to
  pick: it comes from GPS (Kīhei or Maliko within 15 km, else none). Foil
  and board rows show only once the rider's gear is known (Apple Watch:
  sent by the phone; Wear OS: the linked rider's runs.csv, fetched by the
  watch), defaulting to the last used there; Live on or off. Nothing
  records until Start. Wear OS asks for location, sensors and
  notifications on the first Start.
- Pins: during a run, the Action button (Apple Watch Ultra, with the same
  Settings → Action Button → Workout → Downwind Pro) drops a timestamped
  pin (`App/PinIntent.swift`, donated as the button's next action once the
  workout session runs). The journal keeps `{"k":"pin"}` lines; the GPX
  has each as a `<wpt>` of type `pin` at the nearest fix, and the import
  puts them in `run_pins`. A tap and "📍 Pin N dropped" say it took. Not
  on Wear OS yet.
- Recording keeps GPS at 1 Hz and heart rate going with the screen off,
  and every fix and sample is appended to the run's journal (JSON lines)
  and forced to storage every 5 s. Apple Watch: a HealthKit workout
  session (paddle sports, outdoor); Start turns Water Lock on.
  Wear OS: a foreground service with the watch's GPS, the heart rate
  sensor and a wake lock (`apps/android/shared/.../record/Recorder.kt`); Wear OS has no
  app-controlled water lock, so use the watch's touch lock.
- Every 10 s a watchdog restarts GPS after 30 s without a fix (Apple
  Watch: and starts a new workout session if the system ended it).
  Journal write failures (storage full) show on screen; points stay in
  memory for live and the upload.
- The run pages: each a layout (one big, two, one big + two, four) with a
  field and units per slot. Fields: duration, clock, heart rate, 3 s
  speed, max 3 s speed over 5 min, top speed, distance, wind now (spot's
  lead station), live, GPS. km/h by default. Speeds skip poor-accuracy
  fixes and impossible jumps. Apple Watch: set up on the phone (You → Run
  screen, up to 5 pages, optional tap on each new 5-minute
  max). Wear OS: the standard two pages (duration, heart rate, speed,
  max 5′; distance, wind, live). The top line is only for problems (no
  GPS, live failing).
- Stop: swipe right to the Stop page left of the run pages and hold the
  ring 2 s (Apple Watch: turn the crown to clear Water Lock first).
  Letting go early keeps recording. A run left 30 min without moving
  stops itself, ending at the last movement, and every run is trimmed to
  its last movement plus 30 s. During a run the conditions refresh only
  every 5 min and run events wait: the radio is for the live track.
- Crash: Apple Watch: watchOS relaunches the app with the workout and the
  same journal carries on. Wear OS: the service restarts (or opening the
  app resumes the run) on the same journal. If that doesn't happen (reboot,
  dead battery), the next launch saves the journal as the run once it's
  10 min old.
- Live: every 10 s the points since the server's `last` go to
  `POST /app/live` (signed, ≤900 points a batch, GPS speed in m/s, heart
  rate), oldest first after a gap; at Stop the last batch says `ended`
  at once. `Shared/LiveSender.swift`, `apps/android/shared/.../record/LiveSender.kt`.
- At Stop the run becomes a GPX (heart rate as Garmin
  TrackPointExtension) uploaded with `source: watch/<version>` (Wear OS:
  `wear/<version>`) and imported like any other upload, replacing a run
  already there. It goes straight from
  the watch; a summary shows distance, time, top speed, average heart
  rate and where the upload stands. The name page lists the last 10 runs
  recorded on the watch with their state. Journal and GPX stay on the
  watch 7 days after the server has the run. Apple Watch also: saved to
  Health with its route, and sent to the phone, which lists it with its
  uploads, saves it to iCloud Drive/Downwind Pro/Runs/ and sends it too if
  the server doesn't have it (same id, one upload). Wear OS: a watch whose
  name isn't linked yet keeps the run and tries again hourly; with the
  Android phone app (`apps/android/phone`) it also hands each run to the phone
  (same id, Downloads/Downwind Pro/Runs/) and takes the phone's gear and
  run screen. `App/RunUploads.swift`, `Phone/Uploads.swift`,
  `apps/android/wear/.../record/RunUploads.kt`, `apps/android/phone/.../Uploads.kt`.

### Who's out (Apple Watch and Wear OS)

- The page after Today's pick (`downwindpro://out` on Apple Watch):
  everyone recording live now, like Find My's people list. Nearest first.
  Each row has an arrow pointing at them from here, turned with the
  watch's compass (north-up with an N when there's none), the distance,
  and where they are with their speed, e.g. "passing Ka'a · 24 km/h". A
  run that ended in the last 30 min stays, dimmed. Your own rider is left
  out. Tap a rider for a big arrow and distance, "passing Ka'a, toward
  Kahului Harbor", speed, heart rate, minutes out and the last point's age.
  A replay (dwp-live-replay) says "Replay of 2026-12-02 14:05", dimmed,
  after the real riders.
- Data: dwp-api `GET /public/live?after=T` every 10 s while the page is on
  screen (everything first, then only newer points), last poll cached.
  Place names are the beaches in `db/beaches.kml`; after changing the KML,
  run `apps/apple/beaches-json` to refresh `DwpFeed/.../Resources/beaches.json`
  (the Wear OS app ships the same file). Logic and tests in
  `DwpFeed/WhosOut.swift` (Wear OS: `feed/WhosOut.kt`), polling in
  `Shared/WhosOut.swift` (Wear OS: `record/OutNow.kt`), the watch page in
  `App/WhosOutPage.swift` (Wear OS: `ui/WhosOutPage.kt`), the phone's in
  `Phone/RunScreens.swift`.

### iPhone only (and the Android phone app)

The Android phone app (`apps/android/phone`, see its README) does all of this too,
with the Wear OS watch: recording, the live map, You, GPX upload, the run
screen editor (sent to the watch) and the watch's runs, over the Wearable
Data Layer instead of WatchConnectivity.

- The person button opens "You": the device's name and link status, basic
  stats from the rider's runs.csv with a link to their site, then
  the last 10 uploads with their state (waiting to send, waiting to import,
  importing, imported with the bot's report, failed with why).
- Notifications (You → "Notifications"): a list of crews, each saying the
  same four kinds — going, start, end and messages. The ones this device's
  rider is in, then the two that cover everyone: "Any Registered User" and
  "Unregistered users", both of which are this device's own switches. Each
  opens what that crew says; a real crew's four are this rider's own in it,
  saved to dwp-api (`POST /app/crews/flags`), and any crew that says notify
  wins. Each rider is covered by exactly one of the two. Help requests and
  "when they're nearly there" keep their own guards. A replay never notifies.
- GPX upload: share a .gpx to the app ("Open in Downwind Pro"). Pick the
  foil and board (the linked rider's gear from their runs.csv, most recently
  used first and the default; "New…" for one never ridden) and upload. It's
  accepted on the phone at once; sending, the import and the report happen
  later on their own (dwp-api's `api/src/API/Uploads.hs`, the bot's `phone_uploads.py`),
  and a notification says when it's imported or failed. A failed one can
  be tried again with other picks. Logic and tests in `DwpFeed/Uploads.swift`,
  sending in `Phone/Uploads.swift`.
- Recording (toolbar ● button): foil, board, Share live, Start. GPS keeps
  going with the screen locked (`CLLocationUpdate.liveUpdates` under a
  background activity session); the same journal, live sending
  (`Shared/LiveSender.swift`) and upload path as the watch, source
  `phone/<version>`, imported like the watch's. No heart rate. Run pages are the same
  setup as the watch's, bigger; Hold to stop. `Phone/Recorder.swift`,
  `Phone/RunScreens.swift`.
- Recording on both: while the watch records it tells the phone (Pairing).
  The phone then leaves live to the watch, and its own run waits (held)
  for the watch's run, which goes instead (the phone's is kept as a backup
  and in iCloud Drive as "… phone.gpx"). If no watch run comes within 3 h,
  the phone's goes.
- Live map (toolbar people button, and Out now on the run screen), like
  downwind.pro/live.html: every rider's whole trail on a satellite map,
  name dots, a card each (speed, max 5 min, HR, km, time out, how far and
  which way from you; tap to go there, arrow for the big arrow page).
  Trails merged in `DwpFeed/LiveTrails.swift` (keep in step with
  `web/lib/components/live-map.js`), polled by `Shared/WhosOut.swift`,
  drawn in `Phone/LiveMap.swift`.

## Tests

- `swift test` in `DwpFeed/` (any Mac or Linux with Swift).
- `apps/apple/test` on the Mac (or ⌘U on the DwpPhone scheme): the same
  package and smoke tests locally.
- `PhoneTests/CrewTests.swift` reads `api/test/golden/crews.json`, the exact
  bytes dwp-api sends, and says the phone reads them back — the other half of
  a Haskell test (`api/test/Spec/JsonSpec.hs`) that says the generator makes
  those bytes. It is a unit test running in the app, not a UI test: a UI
  testing bundle is a separate process, so `@testable import DwpPhone` there
  compiles and then has nothing to link the app's symbols against.
- The "iPhone app" GitHub workflow (`.github/workflows/apple.yml`), on
  demand from Actions → Run workflow: package tests, a simulator build, a
  hang probe (screenshot and thread sample 12 s after launch, artifact
  `hang-probe`) and the smoke test (`PhoneUITests/`): main screen within
  2 s, spot pages switch, Record / Live map / You open and close, each
  step within 3 s.

## Timing

- `apps/apple/timing` on the Mac: a Release build in an iPhone simulator,
  launched with `DWP_TIMING_DIR`. Use the app, press Return, and it prints
  one row per screen: time to first draw, to its data, to ready, the longest
  main-thread stall, and requests, kB and cached copies read per visit
  (`timing-summary.py`). Then the slowest visits and the files fetched most.
- The walk in `apps/apple/test` writes the same table to
  `build/logs/timing.txt`, from a Debug build with the test tool reading
  every screen: good for comparing screens, not for absolute times.
- How: `Timing` in DwpFeed logs events (screens from `.screenName`, every
  `URLSession.shared` request through `TimedNet`, cached reads in SiteFiles
  and FeedClient, late frames from `FrameClock`, `Phone/Timing.swift`).
  Without `DWP_TIMING_DIR`, which only a simulator launch has, it's off.

## Build and install

The usual way onto the watch is TestFlight (below): run `apps/apple/release`.

To work on it in Xcode or the simulator:

```sh
(cd apps/apple/DwpFeed && swift test)   # decode tests against sample feed files
apps/apple/gen                          # generates the project, team from apps/apple/TEAM
open apps/apple/DwpWatch.xcodeproj
```

Pick the DwpWatch scheme and a watch simulator, then Run. The team ID only
lives in `apps/apple/TEAM`; nothing else needs it.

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
  and pick Features → Location → a GPX of a real run, or use Xcode's
  Debug → Simulate Location, which lists every .gpx in `examples/` plus
  `replay.gpx` (they're `fileGroups` in `project.yml`, so drop a new one in
  `examples/` and rerun `xcodegen`). `gpx-replay` turns a run into one.

## TestFlight

Needs the paid Apple Developer Program, and either an Apple account signed in
to Xcode (Settings → Accounts) or an App Store Connect API key. The key is what
works over ssh/mosh, where Xcode's account isn't reachable:

- App Store Connect → Users and Access → Integrations → App Store Connect API →
  Team Keys → +, access **Admin** (cloud signing for distribution needs it).
- Download the .p8 (only once) to `~/.config/dwp/asc/AuthKey_<KEYID>.p8`, keep
  the file name as Apple gives it, and `chmod 600` it.
- Put the Issuer ID shown above the keys list in `~/.config/dwp/asc/issuer`.

`release` also checks that the login keychain is unlocked before archiving, and
over ssh offers `security unlock-keychain`.

Already done: the team ID (N6X26WACUN) is in `apps/apple/TEAM`, and the app
exists in App Store Connect as `pro.downwind.app`.

1. Run `apps/apple/release`. It regenerates the project, archives the iPhone app
   with the watch app inside, gives it a fresh build number and uploads it to
   TestFlight, for internal testers and (after Beta App Review) external ones.
2. The first time, add yourself as an internal tester under TestFlight in App
   Store Connect. Install from the TestFlight app on the iPhone, and the watch
   app installs from TestFlight on the watch.
