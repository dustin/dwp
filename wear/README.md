# downwind.pro on Wear OS

The Wear OS app, "Downwind Pro": Kīhei and Maliko conditions, a tile per
spot, and complications, from the same `live/watch/*.json` feed as the
Apple Watch app (`watch/`). What it shows is listed once, for both watches,
under "Features" in [`watch/README.md`](../watch/README.md). Keep the two
apps and that list in step.

Kotlin, Compose for Wear OS, Tiles and the complications data source API.
It runs on the watch alone and needs Wear OS 3 or later. The Android phone
app (`android/`) is optional: with it, the watch follows the phone's link,
takes its gear and run screen, and hands it each recorded run
(`app/.../Pairing.kt`, Wearable Data Layer).

- `shared/` is a Gradle module the phone app uses too (it includes
  `../wear/shared`). It holds `feed/` (the feed models, client, a small
  shared cache, the time, staleness and compass helpers, recording, uploads,
  Who's out and the live map's trails; they mirror
  `watch/DwpFeed/Sources/DwpFeed/`, with the tests), `Runs.kt` (run events
  and the signing key) and `record/` (the recorder, live sending, Who's out,
  gear and run screen prefs). Packages stay `pro.downwind.wear.*`.
- `ui/` is the app: Today's pick, then one page per spot. Swipe sideways
  between them; scroll or turn the crown for water, tide, swell and the
  forecast. It refreshes on every return to the screen and every 30 s
  while there, and after each fetch asks the tiles and complications to
  redraw.
- The app opens on Today's pick (from `summary.json`), then Who's out,
  then the spots, the pick's first. There's a Today's pick tile and complication too; both go
  blank at HST midnight until the next day's pick arrives.
- Runs today (going / went / ratings) is on each spot page and under
  Today's pick. `feed/Runs.kt` holds the state and outbox logic (tested);
  `Runs.kt` signs batches with the watch's own Ed25519 key (Tink), kept
  with its seq counter encrypted under an Android Keystore key, and posts
  them to `api.downwind.pro/v1/events` after each tap, while the app is
  open and on daytime complication updates.
- The last page is your name: saving it asks dwp-api (as `claim` with the
  next send, or one eventless send) to know this watch by that name, and
  shows whether it's waiting, linked or refused, plus the device id the
  bot's !people lists. Saving is local; sending is in the background.
- Recording runs (`shared/.../record/`, uploads in `app/.../record/RunUploads.kt`): Start run at the bottom of Today's pick
  (foil and board from the linked rider's runs.csv, Live on or off), then
  a foreground service records the watch's GPS at 1 Hz and the heart rate
  sensor into an append-only journal (`feed/Recording.kt`, tested), keeps
  a wake lock, restarts GPS after 30 s without a fix, stops itself after
  30 min without moving, and survives the app dying (the service
  restarts, or opening the app resumes the run; a journal left unfinished
  for 10 minutes is saved as the run). The run pages are
  `feed/RunScreen.kt`'s standard screen; swipe right to Stop and hold 2 s.
  Live points go to `api.downwind.pro/v1/live` every 10 s
  (`LiveSender.kt`); at Stop the GPX with heart rate goes to
  `/v1/uploads` and is imported (`RunUploads.kt`; `TRIAL` would keep it
  for comparison only), a copy goes to the phone app if there is one, and
  the run pages are the phone's run screen setup once it has sent one
  (else the standard two). The name page
  lists the last 10 runs with their state. Use the watch's touch lock
  against splashes.
- Who's out is the page after Today's pick: riders live now from
  `GET /v1/live`, nearest first, with an arrow from here (turned by the
  compass) and place names from the Apple Watch package's `beaches.json`
  (`feed/WhosOut.kt`, tested; `record/OutNow.kt`, `ui/WhosOutPage.kt`).
- The whole feature list, kept in step with the Apple Watch app, is in
  `watch/README.md` ("Features").
- `tile/` holds a tile per spot (Kīhei wind, Maliko wind). Its timeline has
  an entry for every 5 minutes, so the age counts up and the reading greys
  at 15 minutes even between refreshes; the system asks again every 15.
- `complication/` holds a complication per spot in the ranged value (speed
  on a 0–35 kn ring), short text and long text types. The picker's
  preview names the spot ("MAL 89°"); on the face it's just speed and
  degrees, and the long text starts with the name. Direction
  is always in degrees, with an arrow pointing downwind. Readings 15–60 min old show
  "~17" or "Old:", older ones "–". The long text's age counts up on its own.
  Watch faces refresh them about every 15 minutes.
- Tests decode the Apple Watch package's sample files
  (`watch/DwpFeed/Tests/DwpFeedTests/Fixtures`), so both apps read one
  shape.

## Build

GitHub Actions (`.github/workflows/wear.yml`) runs the tests and builds the
APK on every push to main that touches `wear/`. Changes to `wear/shared`
also build the phone app (`.github/workflows/android.yml`). The APK is the
`downwind-pro-wear` artifact on the run's page.

Locally, with the Android SDK (Android Studio, or `ANDROID_HOME` set):

```sh
cd wear
./gradlew test assembleDebug
```

Every build is signed with the debug key in `app/debug.keystore`, so a new
build installs over the old one.

## Try it in an emulator

`wear/flake.nix` brings up a Wear OS 5 emulator; no Android Studio or
Homebrew needed. The first run downloads the SDK and system image (a few GB).

One command does it all: downloads the newest CI build (cached in
`~/.cache/dwp-wear/`), starts the emulator if no watch is connected (it
keeps running), installs and opens the app. Run it again for a newer build.

```sh
nix run ./wear#try
```

Or step by step:

```sh
nix run ./wear#apk                   # the newest CI build's app-debug.apk
nix run ./wear#emulator              # leave it running
nix run ./wear#adb -- install -r app-debug.apk
```

Then open Downwind Pro from the app list (press the crown button), or
`nix run ./wear#adb -- shell am start -n pro.downwind.app/pro.downwind.wear.ui.MainActivity`.
`nix run ./wear#screenshot` saves the watch screen as a round PNG with
clear corners. The emulator's "…" panel has the crown (rotary input) and buttons. The AVD
is made once; after changing `flake.nix`, `rm -rf ~/.android-wear-dwp` so
it's made again.

## Install on a watch

Until there's a Play Store listing, install the APK over Wi-Fi with `adb`:

1. On the watch: Settings → System → About → tap the build number 7 times.
   Then Settings → Developer options → turn on ADB debugging and Wireless
   debugging.
2. In Wireless debugging, tap "Pair new device" and note the pairing code
   and address, then pair and connect from a computer on the same Wi-Fi:

   ```sh
   adb pair <ip>:<pairing port>     # enter the code
   adb connect <ip>:<port>          # the port shown on the Wireless debugging screen
   adb install -r app-debug.apk
   ```

3. Open Downwind Pro from the app list. Add tiles by swiping to the end of
   the tiles and tapping +; add complications by long-pressing the watch
   face, Edit, and picking "Kīhei wind" or "Maliko wind".
