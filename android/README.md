# downwind.pro on an Android phone

The Android phone app, "Downwind Pro": the companion to the Wear OS app
(`wear/`), doing what the iPhone app does (`watch/Phone/`, listed under
"iPhone only" in [`watch/README.md`](../watch/README.md)). Kotlin and
Compose (Material 3), dark like the watches. It needs Android 11 or later.

- Conditions: Today's pick on top, then a Kīhei / Maliko picker over that
  spot's page (wind, rating, Wailea water, tide, swell, forecast) with Runs
  today. Pull to refresh; it refreshes on every return and every 30 s.
- You (the person button): your name and link status, device id, stats from
  your runs.csv with a link to your site, the watch, the Run screen editor,
  and the last 10 uploads with their state. Tap one for the bot's report,
  the run's page, or Try again.
- GPX upload: share or open a .gpx with Downwind Pro. Pick the foil and
  board (your gear, most recent first; "New…" for one never ridden) and
  Upload. It's accepted at once; sending, the import and the report happen
  later on their own (in the app, and from WorkManager every 15 min while
  something's unfinished), and a notification says when it's imported or
  failed.
- Recording (the red button): foil, board, Share live, Start. A foreground
  service keeps GPS going with the screen off. The run pages are the run
  screen setup, Hold to stop, then a summary. Same journal, live sending and
  upload path as the watch (`wear/shared`), source `phone/<version>`, no
  heart rate. Each run is also saved to Downloads/Downwind Pro/Runs.
- Live map (the pin button, and Out now while recording), like
  downwind.pro/live.html: every rider's trail on satellite imagery (Esri
  World Imagery through MapLibre, no key), a card each with speed, max 5′,
  heart rate, km, time out, where along the coast and how far from you. Tap
  a card to go there, the arrow for the big arrow page.
- The watch (Wearable Data Layer, `Pairing.kt` here and in `wear/app`):
  the watch tells the phone its device id (the phone vouches for it, so the
  watch follows the phone's link) and when it's recording (the phone then
  leaves live to the watch and holds its own copy of the run until the
  watch's arrives, or 3 h). The phone sends the watch your gear and the run
  screen. Each run the watch records also comes to the phone's uploads
  (same id; the watch still sends it itself).

## Code

- `app/src/main/java/pro/downwind/phone/`: the app. `Uploads.kt` (states in
  the shared `feed/Uploads.kt`), `Pairing.kt`, and a file per screen.
- The feeds, run events and signing key, the recorder, live sending, Who's
  out and their tests are the Wear OS app's, in the `wear/shared` Gradle
  module, which `settings.gradle.kts` includes from `../wear/shared`. Tests
  for it run in the Wear OS workflow.
- Both apps are `pro.downwind.app`, signed with `wear/app/debug.keystore`:
  the Data Layer only pairs apps with the same id and key.

## Try it in an emulator

`android/flake.nix` brings up an Android 14 Pixel-sized emulator with Google Play
services; no Android Studio or Homebrew needed. The first run downloads the
SDK and system image (a few GB).

```sh
nix run ./android#try
```

downloads the newest CI build (cached in `~/.cache/dwp-phone/`), starts the
emulator if no phone is connected (it keeps running), installs and opens the
app. Run it again for a newer build. It skips watches, so the Wear OS
emulator (`nix run ./wear#try`) can run alongside. `nix run ./android#adb`
is adb. The AVD is made once; after changing `flake.nix`,
`rm -rf ~/.android-phone-dwp` so it's made again.

## Build

GitHub Actions (`.github/workflows/android.yml`) builds the APK on every
push to main that touches `android/` or `wear/shared/`. The APK is the
`downwind-pro-phone` artifact on the run's page. Install it with
`adb install -r app-debug.apk`, or download it on the phone and open it
(allow installing from that app when asked).

Locally, with the Android SDK:

```sh
cd android
./gradlew assembleDebug
```
