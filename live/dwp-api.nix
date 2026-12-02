# Home-manager module for dwp-api: takes the watch and phone apps' run
# events (going / went / ratings, run_events.py) into a SQLite log, as a
# systemd user service on aws1 behind nginx at api.downwind.pro. Imported by
# live/hm-module.nix. Also points live-wind at the log for the counts in
# live/watch/*.json, and backs the log up hourly with rclone.
#
#   services.dwp-api = {
#     enable = true;
#     tokenFile = config.my.secrets.dwp-api-token.path;  # for run-events-sync
#     rcloneConfig = config.my.secrets.rclone-config.extra.dwp-live.path;
#     backupDest = "s3:<private bucket>/dwp-api";
#   };
#
# nginx (system config): api.downwind.pro -> http://127.0.0.1:8484, with
# proxy_set_header X-Real-IP $remote_addr.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.dwp-api;
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./dwp-api ./run_events.py ];
  };
  python = pkgs.python3.withPackages (ps: [ ps.cryptography ]);
  db = "${cfg.stateDir}/events.sqlite";
  api = pkgs.writeShellApplication {
    name = "dwp-api";
    runtimeInputs = [ python ];
    text = ''
      mkdir -p ${lib.escapeShellArg cfg.stateDir}
      exec python3 ${src}/dwp-api --db ${lib.escapeShellArg db} \
        --listen ${lib.escapeShellArg cfg.listen} \
        ${lib.optionalString (cfg.tokenFile != null) "--token-file ${lib.escapeShellArg cfg.tokenFile}"} "$@"
    '';
  };
  backup = pkgs.writeShellApplication {
    name = "dwp-api-backup";
    runtimeInputs = [ pkgs.sqlite pkgs.rclone pkgs.coreutils ];
    text = ''
      tmp=$(mktemp -d)
      trap 'rm -rf "$tmp"' EXIT
      sqlite3 ${lib.escapeShellArg db} ".backup '$tmp/events.sqlite'"
      rclone copyto "$tmp/events.sqlite" ${lib.escapeShellArg cfg.backupDest}/events.sqlite
      rclone copyto "$tmp/events.sqlite" ${lib.escapeShellArg cfg.backupDest}/daily/"$(date +%F)".sqlite
    '';
  };
in
{
  options.services.dwp-api = with lib; {
    enable = mkEnableOption "dwp-api, the apps' run events";
    listen = mkOption {
      type = types.str;
      default = "127.0.0.1:8484";
      description = "HOST:PORT; nginx proxies api.downwind.pro here.";
    };
    stateDir = mkOption {
      type = types.str;
      default = "${config.xdg.stateHome}/dwp-api";
      description = "Where the SQLite log (events.sqlite) lives.";
    };
    tokenFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Bearer token for GET /v1/events (db/run-events-sync). Null: GET is refused.";
    };
    rcloneConfig = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "An rclone config for backupDest (RCLONE_CONFIG).";
    };
    backupDest = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "rclone destination for the hourly backup (latest plus one per day). Keep it private.";
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isLinux) {
    systemd.user.services.dwp-api = {
      Unit = {
        Description = "downwind.pro run events API";
        After = [ "network-online.target" ];
      };
      Service = {
        ExecStart = lib.getExe api;
        Restart = "always";
        RestartSec = 5;
      };
      Install.WantedBy = [ "default.target" ];
    };

    # live-wind reads the log (read-only) for the people counts.
    services.dwp-live-wind.eventsDb = lib.mkDefault db;

    systemd.user.services.dwp-api-backup = lib.mkIf (cfg.backupDest != null) {
      Unit.Description = "Back up the dwp-api event log";
      Service = {
        Type = "oneshot";
        ExecStart = lib.getExe backup;
        Environment = lib.optionals (cfg.rcloneConfig != null) [ "RCLONE_CONFIG=${cfg.rcloneConfig}" ];
      };
    };
    systemd.user.timers.dwp-api-backup = lib.mkIf (cfg.backupDest != null) {
      Unit.Description = "Hourly dwp-api log backup";
      Timer = {
        OnCalendar = "hourly";
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}
