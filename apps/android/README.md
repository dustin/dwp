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

Locally, with the Android SDK (Android Studio, or `ANDROID_HOME` set):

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

Each downloads the newest CI build (cached in `~/.cache/dwp-wear/` and
`~/.cache/dwp-phone/`), starts its emulator if no such device is connected
(it keeps running), installs and opens the app. Run it again for a newer
build. They can run side by side.

The rest:

```sh
nix run ./apps/android#apk-wear          # the newest CI build's wear-debug.apk, here
nix run ./apps/android#apk-phone         # the same for the phone
nix run ./apps/android#emulator-wear     # just the watch emulator; leave it running
nix run ./apps/android#emulator-phone    # just the phone emulator
nix run ./apps/android#screenshot        # the watch screen as a round PNG, clear corners
nix run ./apps/android#adb -- devices
```

The watch emulator's "…" panel has the crown (rotary input) and buttons.
The AVDs are made once, in `~/.android-wear-dwp` and `~/.android-phone-dwp`;
after changing `flake.nix`, remove the one you changed so it's made again.
