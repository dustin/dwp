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
        };
      in
      {
        apps = {
          # nix run ./wear#emulator
          emulator = { type = "app"; program = "${emulator}/bin/run-test-emulator"; };
          # nix run ./wear#adb -- install -r app-debug.apk
          adb = { type = "app"; program = "${pkgs.android-tools}/bin/adb"; };
        };
      });
}
