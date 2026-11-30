# downwind.pro on the watch

A watchOS app and complications showing Kīhei and Maliko conditions from
`live/watch/*.json`, which `live/live-wind` writes on aws1 (see
`live/watch_feed.py`). The plan lives in the project's "downwind.pro on the
watch" doc.

- `DwpFeed/` is a Swift package. `DwpFeed` holds the feed models and client
  (Foundation only), and `DwpUI` holds the small SwiftUI parts the app and the
  complications share (class colors, wind dial, sparkline, badge).
- `App/` is the watch app. Each spot gets a page, best bet first. Swipe
  sideways between them and scroll down for the forecast. It refreshes every
  minute while open and asks for a background refresh every 15 min from
  05:30 to 19:30 HST, which reloads the complications.
- `Widgets/` holds the complications. Kīhei and Maliko each come in circular,
  corner, rectangular and inline families. The arrow points downwind; the
  circular notch marks where the wind comes from.

A later recording mode can join this app, or ship as a second app on the
same package.

## Build and install

You need Xcode 15 or newer on the Mac and the watch paired to it (or
a simulator).

```sh
cd watch
(cd DwpFeed && swift test)          # decode tests against sample feed files
DWP_TEAM=XXXXXXXXXX nix run nixpkgs#xcodegen   # your Apple team ID
open DwpWatch.xcodeproj
```

In Xcode, pick the DwpWatch scheme and your watch, then Run. If Xcode can't
see the watch, pick the **DwpPhone** scheme and your iPhone instead. That
installs the small companion app (`Phone/`), which carries the watch app.
Then open the iPhone's Watch app, find downwind under Available Apps, and
tap Install. With a free
Apple account the install lasts 7 days; a paid developer account makes
it last a year, and TestFlight needs a paid one.

To add a complication, long-press the watch face, choose Edit, and look
under "downwind".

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

1. Put your team ID (developer.apple.com → Account → Membership details) in
   `watch/TEAM` and commit it. A team ID isn't secret.
2. Once, in App Store Connect: Apps → + → New App, platform iOS, bundle ID
   `pro.downwind.app`, any unique name and SKU.
3. Run `watch/release`. It regenerates the project, archives the iPhone app
   with the watch app inside, gives it a fresh build number and uploads it to
   TestFlight (internal testing only).
4. The first time, add yourself as an internal tester under TestFlight in App
   Store Connect. Install from the TestFlight app on the iPhone, and the watch
   app installs from TestFlight on the watch.
