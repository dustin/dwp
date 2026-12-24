# Home-manager module for the half-hourly buoy job (./update-buoys): every
# Hawaiʻi buoy's readings and spectra into the database, the latest Pauwela
# report to MQTT (ocean/buoy-update), then forecast-ingest and a publish
# (through publishd). A systemd user timer at :10 and :40 (Linux; on
# pitrick, next to the database).
#
#   services.dwp-buoys.enable = true;
#
# It needs the database (db holding quack-init.sql) like every dwp tool, and
# the broker as "mqtt".
{ config, lib, pkgs, ... }:
let
  cfg = config.services.dwp-buoys;
  duckdb = if lib.versionAtLeast pkgs.duckdb.version "2" then pkgs.duckdb
    else pkgs.callPackage ../nix/duckdb.nix { inherit (pkgs) duckdb; };
in
{
  options.services.dwp-buoys = with lib; {
    enable = mkEnableOption "the half-hourly buoy job (update-buoys)";
    package = mkOption {
      type = types.package;
      default = pkgs.callPackage ./tools.nix { inherit duckdb; };
    };
    db = mkOption {
      type = types.str;
      default = "${config.home.homeDirectory}/.config/duckq/dwp";
      description = "DWP_DB: a directory whose quack-init.sql connects to the database.";
    };
    api = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "http://aws1:8485";
      description = "DWP_API: dwp-api's /backend listener (tailnet), for the run events sync (run-events-sync). Null skips it.";
    };
    apiTokenFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "DWP_API_TOKEN_FILE: dwp-api's bearer token, which /backend needs. Null skips the sync.";
    };
    apiBackup = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "s3:backup.west.spy.net/dwp-api";
      description = "DWP_API_BACKUP: rclone destination for dwp-api's log (./api-backup, latest plus one per day). Keep it private. Null skips it.";
    };
    rcloneConfig = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "RCLONE_CONFIG: a config with apiBackup's remote (null for rclone's default).";
    };
    onCalendar = mkOption {
      type = types.str;
      default = "*-*-* *:10,40:00";
      description = "When to run (systemd OnCalendar).";
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isLinux) {
    systemd.user.services.dwp-buoys = {
      Unit.Description = "dwp buoys, forecasts and publish";
      Service = {
        Type = "oneshot";
        ExecStart = lib.getExe' cfg.package "dwp-update-buoys";
        Environment = [ "DWP_DB=${cfg.db}" ] ++ lib.optional (cfg.api != null) "DWP_API=${cfg.api}"
          ++ lib.optional (cfg.apiTokenFile != null) "DWP_API_TOKEN_FILE=${cfg.apiTokenFile}"
          ++ lib.optional (cfg.apiBackup != null) "DWP_API_BACKUP=${cfg.apiBackup}"
          ++ lib.optional (cfg.rcloneConfig != null) "RCLONE_CONFIG=${cfg.rcloneConfig}";
        TimeoutStartSec = "25min";
      };
    };
    systemd.user.timers.dwp-buoys = {
      Unit.Description = "dwp buoys, half-hourly";
      Timer = {
        OnCalendar = cfg.onCalendar;
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}
