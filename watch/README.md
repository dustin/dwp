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

- The app and the widget extension each fetch for themselves. There is no
  App Group, so there's nothing extra to provision.
- Staleness follows the hub's rule. Readings under 15 min old are live,
  under an hour they show greyed, and older ones are hidden.
- The class and forecast blend come from the server. If `wind-quality.json`
  or `wind-forecast.json` change, the watch picks it up with no rebuild.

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
