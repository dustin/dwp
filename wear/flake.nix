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
          # nix run ./wear#adb -- install -r app-debug.apk
          adb = { type = "app"; program = "${pkgs.android-tools}/bin/adb"; };
        };
      });
}
