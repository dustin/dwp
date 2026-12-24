# Home-manager module for dwp-api (the Haskell server in api/): takes the
# watch and phone apps' run events (going / went / ratings), live runs,
# uploads, exports and push registrations into a SQLite log, as a systemd
# user service on aws1 behind haproxy at api.downwind.pro. Imported by
# live/hm-module.nix. Also points live-wind at it for the counts in
# live/watch/*.json, and backs the log up hourly with rclone. tokenFile is
# what /backend needs (pitrick's sync, the bot's imports and !people, replays).
#
#   services.dwp-api = {
#     enable = true;
#     backendListen = "0.0.0.0:8485";  # /backend for pitrick, over the tailnet
#     rcloneConfig = config.my.secrets.rclone-config.extra.dwp-api-backup.path;
#     backupDest = "s3-dwp-api-backup:backup.west.spy.net/dwp-api";  # private: never the public bucket
#   };
#
# haproxy (system config): api.downwind.pro /public/ and /app/ ->
# 127.0.0.1:8484, setting X-Real-IP to the client's address. /backend is
# never on the internet: only backendListen, with the token.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.dwp-api;
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./dwp-live-replay ./beaches.json ];
  };
  db = "${cfg.stateDir}/events.sqlite";
  api = pkgs.writeShellApplication {
    name = "dwp-api";
    runtimeInputs = [ (import ../api/package.nix { inherit lib pkgs; }) ];
    text = ''
      mkdir -p ${lib.escapeShellArg cfg.stateDir}
      export DWP_API_DB=${lib.escapeShellArg db}
      export DWP_API_LISTEN=${lib.escapeShellArg cfg.listen}
      ${lib.optionalString (cfg.tokenFile != null) "export DWP_API_TOKEN_FILE=${lib.escapeShellArg cfg.tokenFile}"}
      ${lib.optionalString (cfg.mqtt != "") "export DWP_API_MQTT=${lib.escapeShellArg "mqtt://${cfg.mqtt}/"}"}
      ${lib.optionalString (cfg.backendListen != null) "export DWP_API_BACKEND_LISTEN=${lib.escapeShellArg cfg.backendListen}"}
      ${lib.optionalString (cfg.apns.keyFile != null) "export DWP_API_APNS_KEY_FILE=${lib.escapeShellArg cfg.apns.keyFile} DWP_API_APNS_KEY_ID=${lib.escapeShellArg cfg.apns.keyId} DWP_API_APNS_TEAM_ID=${lib.escapeShellArg cfg.apns.teamId}"}
      ${lib.optionalString (cfg.fcm.keyFile != null) "export DWP_API_FCM_KEY_FILE=${lib.escapeShellArg cfg.fcm.keyFile}"}
      exec dwp-api
    '';
  };
  # Plays a recent live session or a GPX again as a marked replay, through
  # dwp-api (POST /backend/live/replay, needs tokenFile): the live feed is in its memory.
  replay = pkgs.writeShellApplication {
    name = "dwp-live-replay";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 ${src}/dwp-live-replay --db ${lib.escapeShellArg db} \
        --api ${lib.escapeShellArg "http://${cfg.listen}"} \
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
      description = "Bearer token for /backend (pitrick's sync, the bot, replays). Null: /backend is refused.";
    };
    backendListen = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "0.0.0.0:8485";
      description = "HOST:PORT serving /backend alone (with the token), for pitrick. Only where the firewall keeps it to the tailnet.";
    };
    mqtt = mkOption {
      type = types.str;
      default = "localhost";
      description = "HOST[:PORT] of the broker for the bot's messages (dwp/api/+ out, dwp/bot/+ in: api/src/API/Bus.hs), which the bot connects to directly over the tailnet. \"\" for none.";
    };
    apns = {
      keyFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "APNs auth key (.p8) for live run notifications. Null: devices can still register, nothing is sent.";
      };
      keyId = mkOption {
        type = types.str;
        default = "";
        description = "The APNs key's 10-character Key ID.";
      };
      teamId = mkOption {
        type = types.str;
        default = lib.removeSuffix "\n" (builtins.readFile ../apps/apple/TEAM);
        description = "The Apple developer Team ID (apps/apple/TEAM).";
      };
    };
    fcm.keyFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Firebase service account key (JSON) for live run notifications on Android. Null: Android devices can still register, nothing is sent to them.";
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
    assertions = [{
      assertion = cfg.apns.keyFile == null || cfg.apns.keyId != "";
      message = "services.dwp-api.apns.keyFile needs apns.keyId";
    }];

    home.packages = [ replay ];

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

    # live-wind asks it for the run counts (GET /public/runs).
    services.dwp-live-wind.api = lib.mkDefault "http://${cfg.listen}";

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
