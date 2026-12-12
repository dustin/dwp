# Home-manager module for dwp-api: takes the watch and phone apps' run
# events (going / went / ratings, run_events.py) into a SQLite log, as a
# systemd user service on aws1 behind nginx at api.downwind.pro. Imported by
# live/hm-module.nix. Also points live-wind at the log for the counts in
# live/watch/*.json, and backs the log up hourly with rclone. tokenFile is
# what /backend needs (pitrick's sync, the bot's imports and !people, replays).
#
#   services.dwp-api = {
#     enable = true;
#     backendListen = "0.0.0.0:8485";  # /backend for pitrick, over the tailnet
#     rcloneConfig = config.my.secrets.rclone-config.extra.dwp-live.path;
#     backupDest = "s3-dwp-live:db.downwind.pro/live/...";
#   };
#
# haproxy (system config): api.downwind.pro /public/, /app/ and /v1/ ->
# 127.0.0.1:8484, setting X-Real-IP to the client's address. /backend is
# never on the internet: only backendListen, with the token.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.dwp-api;
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./dwp-api ./dwp-live-replay ./beaches.json ./run_events.py ./app_uploads.py ./app_live.py ./app_push.py ./app_exports.py ./app_health.py ./app_state.py ./api_bus.py ./mqtt_link.py ./feed.py ];
  };
  python = pkgs.python3.withPackages (ps: [ ps.cryptography ps.httpx ps.h2 ]);
  db = "${cfg.stateDir}/events.sqlite";
  api = pkgs.writeShellApplication {
    name = "dwp-api";
    runtimeInputs = [ python ];
    text = ''
      mkdir -p ${lib.escapeShellArg cfg.stateDir}
      exec python3 ${src}/dwp-api --db ${lib.escapeShellArg db} \
        --listen ${lib.escapeShellArg cfg.listen} \
        ${lib.optionalString (cfg.tokenFile != null) "--token-file ${lib.escapeShellArg cfg.tokenFile}"} \
        ${lib.optionalString (cfg.mqtt != "") "--mqtt ${lib.escapeShellArg cfg.mqtt}"} \
        ${lib.optionalString (cfg.backendListen != null) "--backend-listen ${lib.escapeShellArg cfg.backendListen}"} \
        ${lib.optionalString (cfg.apns.keyFile != null) "--apns-key-file ${lib.escapeShellArg cfg.apns.keyFile} --apns-key-id ${lib.escapeShellArg cfg.apns.keyId} --apns-team-id ${lib.escapeShellArg cfg.apns.teamId}"} \
        ${lib.optionalString (cfg.fcm.keyFile != null) "--fcm-key-file ${lib.escapeShellArg cfg.fcm.keyFile}"} "$@"
    '';
  };
  # The same service from the Haskell server (dwp api/), with the same log,
  # listeners, token, broker session and push keys: haskell = false goes
  # back to the Python one, losing nothing (they share the log's format).
  haskellApi = pkgs.writeShellApplication {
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
    runtimeInputs = [ python ];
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
    haskell = mkOption {
      type = types.bool;
      default = false;
      description = "Run the Haskell server (dwp api/) instead of the Python one: same log, settings and broker session. false goes back.";
    };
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
      description = "HOST[:PORT] of the broker for the bot's messages (dwp/api/+ out, dwp/bot/+ in: api_bus.py), which the bot connects to directly over the tailnet. \"\" for none.";
    };
    apns = {
      keyFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "APNs auth key (.p8) for live run notifications (app_push.py). Null: devices can still register, nothing is sent.";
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
      description = "Firebase service account key (JSON) for live run notifications on Android (app_push.py FCM). Null: Android devices can still register, nothing is sent to them.";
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
        ExecStart = lib.getExe (if cfg.haskell then haskellApi else api);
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
