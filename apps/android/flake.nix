{
  description = "Downwind Pro for Wear OS and Android phones: emulators to try it in";
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    flake-utils.url = "github:numtide/flake-utils";
  };
  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs {
          inherit system;
          # The Android SDK is unfree and has its own license.
          config = { allowUnfree = true; android_sdk.accept_license = true; };
        };
        arm = pkgs.stdenv.hostPlatform.isAarch64;
        adb = "${pkgs.android-tools}/bin/adb";
        gh = "${pkgs.gh}/bin/gh";
        abiVersion = if arm then "arm64-v8a" else "x86_64";
        configOptions = {
          "hw.keyboard" = "yes";
          "hw.gpu.enabled" = "yes";
          "hw.gpu.mode" = "auto";
          "showDeviceFrame" = "yes";
        };
        # A Wear OS 5 (API 34) watch. The AVD lives in ~/.android-wear-dwp.
        wearEmulator = pkgs.androidenv.emulateApp {
          name = "dwp-wear-emulator";
          platformVersion = "34";
          inherit abiVersion configOptions;
          systemImageType = "android-wear";
          avdHomeDir = "$HOME/.android-wear-dwp";
          # A round Wear OS hardware profile: crown, side buttons and the
          # watch frame, which the emulator's default device lacks.
          androidAvdFlags = "-d wearos_large_round";
        };
        # An Android 14 (API 34) Pixel with Google Play services, which the
        # watch link needs. The AVD lives in ~/.android-phone-dwp.
        phoneEmulator = pkgs.androidenv.emulateApp {
          name = "dwp-phone-emulator";
          platformVersion = "34";
          inherit abiVersion configOptions;
          systemImageType = "google_apis_playstore";
          avdHomeDir = "$HOME/.android-phone-dwp";
          # "pixel" is in every avdmanager device list (pixel_7 is not).
          androidAvdFlags = "-d pixel";
        };
        # The serial of a connected watch (want = watch) or phone (want =
        # phone), if any, so both emulators can run at once.
        serial = pkgs.writeShellScript "dwp-serial" ''
          for s in $(${adb} devices | awk 'NR > 1 && $2 == "device" { print $1 }'); do
            case "$(${adb} -s "$s" shell getprop ro.build.characteristics 2>/dev/null)" in
              *watch*) [ "$1" = watch ] && { echo "$s"; exit 0; } ;;
              *) [ "$1" = phone ] && { echo "$s"; exit 0; } ;;
            esac
          done
          exit 1
        '';
        # The newest successful CI run's id.
        lastRun = ''$(${gh} run list -R dustin/dwp -w Android -s success -L 1 --json databaseId -q '.[0].databaseId')'';
        # The CI artifact and the APK in it: the watch's release build (R8,
        # not debuggable, as people get it), the phone's debug build.
        artifact = kind: if kind == "wear" then "downwind-pro-wear-release" else "downwind-pro-${kind}";
        apkName = kind: if kind == "wear" then "wear-release.apk" else "${kind}-debug.apk";
        # nix run .#apk-<kind>: that CI build's APK, here.
        apk = kind: {
          type = "app";
          program = "${pkgs.writeShellScript "dwp-${kind}-apk" ''
            set -euo pipefail
            run=${lastRun}
            tmp=$(mktemp -d)
            ${gh} run download "$run" -R dustin/dwp -n ${artifact kind} -D "$tmp"
            # The watch's artifact also has R8's mapping.txt (for retracing a crash).
            find "$tmp" -type f \( -name '*.apk' -o -name mapping.txt \) -exec mv -f {} . \;
            rm -rf "$tmp"
            echo "${apkName kind} from run $run"
          ''}";
        };
        # nix run .#try-<kind>: the newest CI build, on a device, open.
        # Starts the emulator if no such device is connected (it keeps running).
        try = kind: device: emulator: activity: {
          type = "app";
          program = "${pkgs.writeShellScript "dwp-${kind}-try" ''
            set -euo pipefail
            dir=''${XDG_CACHE_HOME:-$HOME/.cache}/dwp-${kind}
            mkdir -p "$dir"
            run=${lastRun}
            if [ ! -f "$dir/$run.apk" ]; then
              tmp=$(mktemp -d)
              ${gh} run download "$run" -R dustin/dwp -n ${artifact kind} -D "$tmp"
              mv "$(find "$tmp" -name '${apkName kind}')" "$dir/$run.apk"
              m=$(find "$tmp" -name mapping.txt); [ -n "$m" ] && mv "$m" "$dir/$run.mapping.txt"
              rm -rf "$tmp"
            fi
            echo "${apkName kind} from run $run"
            ${adb} start-server >/dev/null 2>&1
            if ! s=$(${serial} ${device}); then
              echo "Starting the emulator (log: $dir/emulator.log)…"
              nohup ${emulator}/bin/run-test-emulator >"$dir/emulator.log" 2>&1 &
              pid=$!
              until s=$(${serial} ${device}); do
                if ! kill -0 "$pid" 2>/dev/null; then
                  echo "The emulator stopped:" >&2
                  tail -5 "$dir/emulator.log" >&2
                  exit 1
                fi
                sleep 2
              done
            fi
            until [ "$(${adb} -s "$s" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; do sleep 2; done
            ${adb} -s "$s" install -r "$dir/$run.apk"
            ${adb} -s "$s" shell am start -n pro.downwind.app/${activity}
          ''}";
        };
        tryWear = try "wear" "watch" wearEmulator "pro.downwind.wear.ui.MainActivity";
        # A JDK and an Android SDK, enough to build and test both apps from the
        # command line (./test, and the Android CI workflow, which has temurin
        # 17 and an SDK the runner brings). Declared here rather than assumed
        # installed, so the check runs the same on every machine.
        jdk = pkgs.jdk17;
        # Both compileSdk numbers the modules use, against AGP 8.9.1 — the same
        # numbers CI builds with. The watch and shared are 35, the phone 36,
        # and AGP reaches for its own default build-tools per module; the nix
        # store is read-only, so a version left out here is one AGP cannot
        # install for itself and the build stops.
        sdk = (pkgs.androidenv.composeAndroidPackages {
          buildToolsVersions = [ "35.0.0" "36.1.0" ];
          platformVersions = [ "35" "36" ];
          platformToolsVersion = "36.0.0";
          includeSources = false;
          includeSystemImages = false;
        }).androidsdk;
        sdkHome = "${sdk}/libexec/android-sdk";
      in
      {
        devShells.default = pkgs.mkShell {
          packages = [ jdk sdk pkgs.android-tools ];
          JAVA_HOME = jdk.home;
          ANDROID_HOME = sdkHome;
          ANDROID_SDK_ROOT = sdkHome;
        };
        apps = {
          try-wear = tryWear;
          try-phone = try "phone" "phone" phoneEmulator "pro.downwind.phone.MainActivity";
          apk-wear = apk "wear";
          apk-phone = apk "phone";
          emulator-wear = { type = "app"; program = "${wearEmulator}/bin/run-test-emulator"; };
          emulator-phone = { type = "app"; program = "${phoneEmulator}/bin/run-test-emulator"; };
          # nix run .#screenshot [out.png]: the watch screen, round, with
          # clear corners.
          screenshot = {
            type = "app";
            program = "${pkgs.writeShellScript "dwp-wear-screenshot" ''
              set -euo pipefail
              out=''${1:-wear-$(date +%Y%m%d-%H%M%S).png}
              tmp=$(mktemp -t wear-shot.XXXXXX)
              trap 'rm -f "$tmp"' EXIT
              s=$(${serial} watch) || { echo "No watch connected" >&2; exit 1; }
              ${adb} -s "$s" exec-out screencap -p > "$tmp"
              read -r w h < <(${pkgs.imagemagick}/bin/magick identify -format '%w %h\n' "$tmp")
              ${pkgs.imagemagick}/bin/magick "$tmp" \
                \( -size "''${w}x''${h}" xc:black -fill white \
                   -draw "circle $((w / 2)),$((h / 2)) $((w / 2)),0" \) \
                -alpha off -compose CopyOpacity -composite "$out"
              echo "$out"
            ''}";
          };
          # nix run .#jank [rounds]: on the connected watch (real or emulator),
          # a cold start's time, then scripted swipes through every page and
          # scrolls down each, and Android's own frame stats for them: janky
          # frames and the 50th/90th/99th percentile frame times. Runs
          # try-wear first (emulator if no watch, newest release build).
          jank = {
            type = "app";
            program = "${pkgs.writeShellScript "dwp-wear-jank" ''
              set -euo pipefail
              rounds=''${1:-3}
              pkg=pro.downwind.app
              ${tryWear.program}
              s=$(${serial} watch)
              a() { ${adb} -s "$s" "$@"; }
              flags=$(a shell dumpsys package $pkg | grep 'flags=' || true)
              if [[ "$flags" == *DEBUGGABLE* ]]; then
                echo "Note: a debug build is installed; nix run .#try-wear installs the release build." >&2
              fi
              read -r w h < <(a shell wm size | tail -1 | sed 's/.*: *//; s/x/ /' | tr -d '\r')
              a shell input keyevent KEYCODE_WAKEUP
              a shell am force-stop $pkg
              echo "Cold start:"
              a shell am start -W -n $pkg/pro.downwind.wear.ui.MainActivity | grep -E 'TotalTime|WaitTime' || true
              sleep 4 # first fetch
              a shell dumpsys gfxinfo $pkg reset >/dev/null
              left="$((w * 4 / 5)) $((h / 2)) $((w / 5)) $((h / 2)) 120"
              right="$((w / 5)) $((h / 2)) $((w * 4 / 5)) $((h / 2)) 120"
              up="$((w / 2)) $((h * 3 / 4)) $((w / 2)) $((h / 4)) 200"
              down="$((w / 2)) $((h / 4)) $((w / 2)) $((h * 3 / 4)) 200"
              for r in $(seq "$rounds"); do
                echo "Round ''${r} of ''${rounds}…"
                for p in 1 2 3 4 5; do
                  a shell input swipe $up; sleep 0.6
                  a shell input swipe $down; sleep 0.6
                  if [ "$p" -lt 5 ]; then a shell input swipe $left; sleep 1; fi
                done
                for p in 1 2 3 4; do a shell input swipe $right; sleep 1; done
              done
              echo
              a shell dumpsys gfxinfo $pkg | grep -E '^(Total frames rendered|Janky frames|[0-9]+th percentile|Number [A-Za-z ]+):' | tr -d '\r'
            ''}";
          };
          # nix run .#screenshot-phone [out.png]: the phone's screen as it is
          # (no frame), e.g. for Google Play's phone screenshots.
          screenshot-phone = {
            type = "app";
            program = "${pkgs.writeShellScript "dwp-phone-screenshot" ''
              set -euo pipefail
              out=''${1:-phone-$(date +%Y%m%d-%H%M%S).png}
              s=$(${serial} phone) || { echo "No phone connected (nix run .#try-phone starts one)" >&2; exit 1; }
              ${adb} -s "$s" exec-out screencap -p > "$out"
              echo "$out"
            ''}";
          };
          # nix run .#screenshot-square [out.png]: the watch screen, square and
          # unmasked (Google Play's Wear OS screenshots).
          screenshot-square = {
            type = "app";
            program = "${pkgs.writeShellScript "dwp-wear-screenshot-square" ''
              set -euo pipefail
              out=''${1:-wear-$(date +%Y%m%d-%H%M%S).png}
              s=$(${serial} watch) || { echo "No watch connected" >&2; exit 1; }
              ${adb} -s "$s" exec-out screencap -p > "$out"
              echo "$out"
            ''}";
          };
          # nix run .#play-release [run] [--notes "…"] [--dry-run]: a green CI
          # build's bundles onto Play's testing tracks (phone: Internal testing,
          # watch: Wear OS internal testing). See play-release.py and README.md.
          play-release = {
            type = "app";
            program = "${pkgs.writeShellScript "dwp-play-release" ''
              export DWP_GH=${gh}
              exec ${pkgs.python3.withPackages (ps: [ ps.google-api-python-client ps.google-auth ])}/bin/python3 ${./play-release.py} "$@"
            ''}";
          };
          # nix run .#adb -- devices
          adb = { type = "app"; program = adb; };
        };
      });
}
