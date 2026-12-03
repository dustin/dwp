{
  description = "Downwind Pro for Android phones: an emulator to try it in";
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
        # An Android 14 (API 34) Pixel with Google Play services, which the
        # watch link needs. The AVD lives in ~/.android-phone-dwp.
        emulator = pkgs.androidenv.emulateApp {
          name = "dwp-phone-emulator";
          platformVersion = "34";
          abiVersion = if arm then "arm64-v8a" else "x86_64";
          systemImageType = "google_apis_playstore";
          avdHomeDir = "$HOME/.android-phone-dwp";
          # "pixel" is in every avdmanager device list (pixel_7 is not).
          androidAvdFlags = "-d pixel";
          configOptions = {
            "hw.keyboard" = "yes";
            "hw.gpu.enabled" = "yes";
            "hw.gpu.mode" = "auto";
            "showDeviceFrame" = "yes";
          };
        };
        # The serial of a connected phone (not a watch), if any, so this
        # works with the Wear OS emulator running too.
        phone = pkgs.writeShellScript "dwp-phone-serial" ''
          for s in $(${adb} devices | awk 'NR > 1 && $2 == "device" { print $1 }'); do
            case "$(${adb} -s "$s" shell getprop ro.build.characteristics 2>/dev/null)" in
              *watch*) ;;
              *) echo "$s"; exit 0 ;;
            esac
          done
          exit 1
        '';
      in
      {
        apps = {
          # nix run ./android#emulator
          emulator = { type = "app"; program = "${emulator}/bin/run-test-emulator"; };
          # nix run ./android#try: the newest CI build, on a phone, open.
          # Starts the emulator if no phone is connected (it keeps running).
          try = {
            type = "app";
            program = "${pkgs.writeShellScript "dwp-phone-try" ''
              set -euo pipefail
              gh=${pkgs.gh}/bin/gh
              dir=''${XDG_CACHE_HOME:-$HOME/.cache}/dwp-phone
              mkdir -p "$dir"
              run=$($gh run list -R dustin/dwp -w "Android phone" -s success -L 1 --json databaseId -q '.[0].databaseId')
              if [ ! -f "$dir/$run.apk" ]; then
                tmp=$(mktemp -d)
                $gh run download "$run" -R dustin/dwp -n downwind-pro-phone -D "$tmp"
                mv "$tmp/app-debug.apk" "$dir/$run.apk"
                rm -rf "$tmp"
              fi
              echo "app-debug.apk from run $run"
              ${adb} start-server >/dev/null 2>&1
              if ! s=$(${phone}); then
                echo "Starting the emulator (log: $dir/emulator.log)…"
                nohup ${emulator}/bin/run-test-emulator >"$dir/emulator.log" 2>&1 &
                pid=$!
                until s=$(${phone}); do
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
              ${adb} -s "$s" shell am start -n pro.downwind.app/pro.downwind.phone.MainActivity
            ''}";
          };
          # nix run ./android#adb -- devices
          adb = { type = "app"; program = adb; };
        };
      });
}
