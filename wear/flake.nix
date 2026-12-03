{
  description = "Downwind Pro for Wear OS: an emulator to try it in";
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
        # A Wear OS 5 (API 34) watch. The AVD lives in ~/.android-wear-dwp.
        emulator = pkgs.androidenv.emulateApp {
          name = "dwp-wear-emulator";
          platformVersion = "34";
          abiVersion = if arm then "arm64-v8a" else "x86_64";
          systemImageType = "android-wear";
          avdHomeDir = "$HOME/.android-wear-dwp";
          # A round Wear OS hardware profile: crown, side buttons and the
          # watch frame, which the emulator's default device lacks.
          androidAvdFlags = "-d wearos_large_round";
          configOptions = {
            "hw.keyboard" = "yes";
            "hw.gpu.enabled" = "yes";
            "hw.gpu.mode" = "auto";
            "showDeviceFrame" = "yes";
          };
        };
      in
      {
        apps = {
          # nix run ./wear#emulator
          emulator = { type = "app"; program = "${emulator}/bin/run-test-emulator"; };
          # nix run ./wear#apk: the newest CI build's app-debug.apk, here.
          apk = {
            type = "app";
            program = "${pkgs.writeShellScript "dwp-wear-apk" ''
              set -euo pipefail
              gh=${pkgs.gh}/bin/gh
              run=$($gh run list -R dustin/dwp -w "Wear OS" -s success -L 1 --json databaseId -q '.[0].databaseId')
              rm -f app-debug.apk
              $gh run download "$run" -R dustin/dwp -n downwind-pro-wear
              echo "app-debug.apk from run $run"
            ''}";
          };
          # nix run ./wear#screenshot [out.png]: the watch screen, round,
          # with clear corners.
          screenshot = {
            type = "app";
            program = "${pkgs.writeShellScript "dwp-wear-screenshot" ''
              set -euo pipefail
              out=''${1:-wear-$(date +%Y%m%d-%H%M%S).png}
              tmp=$(mktemp -t wear-shot.XXXXXX)
              trap 'rm -f "$tmp"' EXIT
              ${pkgs.android-tools}/bin/adb exec-out screencap -p > "$tmp"
              read -r w h < <(${pkgs.imagemagick}/bin/magick identify -format '%w %h\n' "$tmp")
              ${pkgs.imagemagick}/bin/magick "$tmp" \
                \( -size "''${w}x''${h}" xc:black -fill white \
                   -draw "circle $((w / 2)),$((h / 2)) $((w / 2)),0" \) \
                -alpha off -compose CopyOpacity -composite "$out"
              echo "$out"
            ''}";
          };
          # nix run ./wear#try: the newest CI build, on the emulator, open.
          # Starts the emulator if no watch is connected (it keeps running).
          try = {
            type = "app";
            program = "${pkgs.writeShellScript "dwp-wear-try" ''
              set -euo pipefail
              gh=${pkgs.gh}/bin/gh
              adb=${pkgs.android-tools}/bin/adb
              dir=''${XDG_CACHE_HOME:-$HOME/.cache}/dwp-wear
              mkdir -p "$dir"
              run=$($gh run list -R dustin/dwp -w "Wear OS" -s success -L 1 --json databaseId -q '.[0].databaseId')
              if [ ! -f "$dir/$run.apk" ]; then
                tmp=$(mktemp -d)
                $gh run download "$run" -R dustin/dwp -n downwind-pro-wear -D "$tmp"
                mv "$tmp/app-debug.apk" "$dir/$run.apk"
                rm -rf "$tmp"
              fi
              echo "app-debug.apk from run $run"
              if ! $adb get-state >/dev/null 2>&1; then
                echo "Starting the emulator (log: $dir/emulator.log)…"
                nohup ${emulator}/bin/run-test-emulator >"$dir/emulator.log" 2>&1 &
                $adb wait-for-device
              fi
              until [ "$($adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; do sleep 2; done
              $adb install -r "$dir/$run.apk"
              $adb shell am start -n pro.downwind.app/pro.downwind.wear.ui.MainActivity
            ''}";
          };
          # nix run ./wear#adb -- install -r app-debug.apk
          adb = { type = "app"; program = "${pkgs.android-tools}/bin/adb"; };
        };
      });
}
