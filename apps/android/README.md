# downwind.pro on Android

One Gradle build with three modules:

- [`wear/`](wear/README.md): the Wear OS app.
- [`phone/`](phone/README.md): the Android phone app, the companion to the
  Wear OS app (optional for it).
- `shared/`: the code both use (feed models, client and their tests, run
  events and the signing key, recording, live sending, Who's out). Packages
  stay `pro.downwind.wear.*`. Its tests decode the Apple app's sample feed
  files (`apps/apple/DwpFeed/Tests/DwpFeedTests/Fixtures`) and use its
  `beaches.json`, so every app reads one shape.

Both apps are `pro.downwind.app`, signed with `debug.keystore` here: the
Data Layer only pairs apps with the same id and key, and every build
installs over the last without uninstalling.

## Build

GitHub Actions (`.github/workflows/android.yml`, "Android") runs the tests
and builds both APKs on every push to main that touches `apps/android/` or
the Apple package's fixtures and resources. The APKs are the
`downwind-pro-wear` and `downwind-pro-phone` artifacts on the run's page.
To put the phone app on a phone, download the APK on it and open it (allow
installing from that app when asked); the watch is in `wear/README.md`.

Locally, the same check from anywhere:

```sh
apps/android/test                    # enters `nix develop .#` if this shell has no JDK or SDK
```

`flake.nix` here declares a `devShell` with JDK 17 and an Android SDK (API
36), so no Android Studio or Homebrew is needed. Inside one, or with
`ANDROID_HOME` set already:

```sh
cd apps/android
./gradlew test assembleDebug         # or :wear:assembleDebug, :phone:assembleDebug
```

## Try it in an emulator

`flake.nix` here brings up a Wear OS 5 watch and an Android 14 Pixel-sized
phone with Google Play services; no Android Studio or Homebrew needed. The
first run of each downloads the SDK and system image (a few GB).

```sh
nix run ./apps/android#try-wear      # newest CI build on the watch emulator (or a connected watch)
nix run ./apps/android#try-phone     # newest CI build on the phone emulator (or a connected phone)
```

The watch gets the release build (R8-shrunk, not debuggable), as people
would; the debug build is still in CI's `downwind-pro-wear` artifact. Each
downloads the newest CI build (cached in `~/.cache/dwp-wear/` and
`~/.cache/dwp-phone/`), starts its emulator if no such device is connected
(it keeps running), installs and opens the app. Run it again for a newer
build. They can run side by side.

The rest:

```sh
nix run ./apps/android#apk-wear          # the newest CI build's wear-release.apk, here
nix run ./apps/android#apk-phone         # the same for the phone
nix run ./apps/android#emulator-wear     # just the watch emulator; leave it running
nix run ./apps/android#emulator-phone    # just the phone emulator
nix run ./apps/android#screenshot        # the watch screen as a round PNG, clear corners
nix run ./apps/android#adb -- devices
```

## Smoothness

```sh
nix run ./apps/android#jank [rounds]     # cold start time, then frame stats for scripted swipes
```

On the connected watch (a real one over `adb` is the truest), it times a
cold start, swipes through every page and scrolls each, three rounds by
default, then prints Android's frame stats: janky frames and the 50th, 90th
and 99th percentile frame times, for the release build (it runs `try-wear` first, starting the emulator if no watch
is connected). Kept smooth by: one clock per page (a tick redraws only that
page), feed times read by hand, and Who's out's GPS, compass and polling
starting only once a swipe settles on it.

The watch emulator's "…" panel has the crown (rotary input) and buttons.
The AVDs are made once, in `~/.android-wear-dwp` and `~/.android-phone-dwp`;
after changing `flake.nix`, remove the one you changed so it's made again.

## Google Play

CI builds signed app bundles on every push to main (artifact
`downwind-pro-play`). To put the newest green one on the testing tracks:

```sh
nix run ./apps/android#play-release                          # phone + watch on Internal testing (watch on the Wear OS track)
nix run ./apps/android#play-release -- --notes "What's new"   # with notes testers see
nix run ./apps/android#play-release -- --dry-run              # upload and check only
```

Testers' phones and watches then update from Play by themselves.

It needs a service account key, once:

1. Google Cloud console: make (or pick) a project, enable the **Google Play
   Android Developer API**, create a service account, and add a JSON key.
   Save it as `~/.config/dwp/play-service-account.json` (or point
   `DWP_PLAY_KEY` at it).
2. Play Console → Users and permissions → Invite new users: the service
   account's email, with the app's **Release to testing tracks** permission.
