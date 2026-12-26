# Home-manager module for matrix-bot: a launchd agent on macOS, a systemd
# user service on Linux. It needs nothing from this flake, so a
# home-manager flake can take dwp as a plain source:
#
#   inputs.dwp = { url = "github:dustin/dwp"; flake = false; };
#   ...
#   imports = [ "${inputs.dwp}/bot/hm-module.nix" ];
#   services.dwp-matrix-bot = {
#     enable = true;
#     homeserver = "sallings.org";
#     rooms = [ "!abc:sallings.org" ];
#     tokenFile = config.sops.secrets.dwp-matrix-token.path;
#   };
#
# bot/matrix-bot, and the db/ commands it runs (add-run, publish,
# drive-sync), come from this source (bot/, db/, live/mqtt_weather.py, live/mqtt_link.py and web/lib/, which the
# import replies' achievements and !forecast read), so a dwp bump updates
# the bot. Set checkout to run a dwp checkout's instead, where edits take
# effect on the bot's next restart.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.dwp-matrix-bot;
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.difference
      (lib.fileset.unions [ ../bot ../live/mqtt_weather.py ../live/mqtt_link.py ../db ../web/lib ])
      (lib.fileset.fileFilter (f: f.hasExt "pyc") ../.);
  };
  root = if cfg.checkout == null then "${src}" else cfg.checkout;
  command = [
    "${cfg.package}/bin/dwp-bot-env"
    "${root}/bot/matrix-bot"
    "--homeserver" cfg.homeserver
    "--token-file" cfg.tokenFile
    "--mqtt" cfg.mqtt
    "--api-mqtt" cfg.apiMqtt
  ]
  ++ [ "--importer" (if cfg.importer.enable then "service" else "here") "--import-workers" (toString cfg.importer.workers) ]
  ++ lib.optional (!cfg.live) "--no-live"
  ++ lib.optionals (cfg.ollama != null) [ "--ollama" cfg.ollama ]
  ++ lib.optionals (cfg.exportUpload != null) [ "--export-upload" cfg.exportUpload "--export-link" cfg.exportLink ]
  ++ lib.concatMap (room: [ "--room" room ]) (lib.optional (cfg.room != null) cfg.room ++ cfg.rooms);
  # The importer service (bot/dwp-importer, dwp #150): imports apart from the bot.
  importerCommand = [
    "${cfg.package}/bin/dwp-bot-env"
    "${root}/bot/dwp-importer"
    "--workers" (toString cfg.importer.workers)
  ]
  # dwp-api's app work (bot/app_work.py): uploads, exports, edits, trims...
  ++ lib.optionals (cfg.apiTokenFile != null) [ "--api-mqtt" cfg.apiMqtt ]
  ++ lib.optionals (cfg.exportUpload != null) [ "--export-upload" cfg.exportUpload "--export-link" cfg.exportLink ];
  # The bot's publishes ask publishd on the same broker it reads weather
  # from (on macOS a launchd agent may only reach it by a Tailscale name).
  publishEnv = lib.optionalAttrs (cfg.mqtt != "") { DWP_MQTT = cfg.mqtt; }
    // lib.optionalAttrs (cfg.rcloneConfig != null) { RCLONE_CONFIG = cfg.rcloneConfig; }
    // lib.optionalAttrs (cfg.originals != null) { DWP_ORIGINALS = cfg.originals; }
    // lib.optionalAttrs (cfg.apiTokenFile != null) { DWP_API = cfg.api; DWP_API_TOKEN_FILE = cfg.apiTokenFile; };
in
{
  # The aws1 publishers (live-wind, surf-alerts, rating) live in ../live;
  # importing them here means a home-manager config that imports this
  # module gets them too.
  imports = [ ../live/hm-module.nix ];

  options.services.dwp-matrix-bot = with lib; {
    enable = mkEnableOption "the downwind.pro Matrix import bot";
    package = mkOption {
      type = types.package;
      default = pkgs.callPackage ./bot-env.nix { };
      description = "dwp-bot-env: runs a command with the bot's tools on PATH.";
    };
    checkout = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "/Users/dustin/prog/dwp";
      description = "A dwp checkout to run bot/matrix-bot from, instead of this source.";
    };
    homeserver = mkOption { type = types.str; example = "sallings.org"; };
    rooms = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "!abc:sallings.org" ];
      description = "Rooms the bot listens in; run alerts and the pinned conditions go to all of them.";
    };
    room = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "One more room, before rooms (the bot's first room keeps its old state files).";
    };
    users = mkOption {
      type = types.attrsOf types.str;
      default = { };
      description = "Ignored: which rider a Matrix user is comes from the riders table (riders.matrix) now.";
    };
    mqtt = mkOption {
      type = types.str;
      default = "mqtt";
      example = "bee1:1883";
      description = "HOST[:PORT] of the broker with the weather/+ station feed (\"\" for none).";
    };
    apiMqtt = mkOption {
      type = types.str;
      default = "100.119.138.16";
      description = "HOST[:PORT] of dwp-api's broker on aws1 (tailnet): its work for the bot comes and goes there directly (\"\" for none).";
    };
    live = mkOption {
      type = types.bool;
      default = true;
      description = "Whether the bot writes live/wind.json (off where services.dwp-live-wind does it).";
    };
    tokenFile = mkOption {
      type = types.str;
      default = "${config.home.homeDirectory}/.config/dwp/matrix-token";
      description = "File holding the bot account's access token.";
    };
    ollama = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "http://100.123.110.66:11434";
      description = "Ollama's URL for !ask (null: the bot's default, localhost).";
    };
    exportUpload = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "http://bee2.lan:8808/export/";
      description = "Where !export PUTs its zips (a copyparty volume that forgets them after 7 days); null turns !export off.";
    };
    exportLink = mkOption {
      type = types.str;
      default = "https://copyparty.sallings.org/export/";
      description = "The same folder as riders reach it; !export's links start with this.";
    };
    api = mkOption {
      type = types.str;
      default = "https://api.downwind.pro";
      description = "dwp-api, for !people / !link / !hide (the apps' people).";
    };
    apiTokenFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "dwp-api's bearer token (services.dwp-api.tokenFile on aws1). Null: !people and friends say they can't.";
    };
    rcloneConfig = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "RCLONE_CONFIG for the bot: its s3 remote (publish) and one remote per Drive rider (drive-sync).";
    };
    importer = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Run the importer as its own service (dwp-importer); off, the bot imports in a thread of its own.";
      };
      workers = mkOption {
        type = types.int;
        default = 2;
        description = "How many riders' runs import at once (each rider's one at a time).";
      };
      wantedBy = mkOption {
        type = types.listOf types.str;
        default = [ "default.target" ];
        example = [ "dwp-holder.target" ];
        description = "systemd user targets that start dwp-importer. Where the DB moves between hosts (the standby), the target that holds it, so the importer, and the apps' work with it, runs only where the DB is writable.";
      };
    };
    matrix.enable = mkOption {
      type = types.bool;
      default = true;
      description = "Run the Matrix bot itself. Off (the standby), only dwp-importer runs: imports and the apps' work, no Matrix (homeserver, rooms and tokenFile go unused).";
    };
    originals = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "s3:backup.west.spy.net/dwp-originals";
      description = "Private rclone path (a remote in rcloneConfig) where every GPX the bot imports is kept for good, and lost room runs come back from (bot/originals.py, dwp #123). Null: nothing is kept.";
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    (lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
      launchd.agents.dwp-matrix-bot = lib.mkIf cfg.matrix.enable {
        enable = true;
        config = {
          Label = "pro.downwind.matrix-bot";
          ProgramArguments = command;
          RunAtLoad = true;
          KeepAlive = true;
          ThrottleInterval = 30;
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/dwp-matrix-bot.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/dwp-matrix-bot.log";
          EnvironmentVariables = {
            HOME = config.home.homeDirectory;
            LANG = "en_US.UTF-8";
          } // publishEnv;
        };
      };
      launchd.agents.dwp-importer = lib.mkIf cfg.importer.enable {
        enable = true;
        config = {
          Label = "pro.downwind.importer";
          ProgramArguments = importerCommand;
          RunAtLoad = true;
          KeepAlive = true;
          ThrottleInterval = 30;
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/dwp-importer.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/dwp-importer.log";
          EnvironmentVariables = {
            HOME = config.home.homeDirectory;
            LANG = "en_US.UTF-8";
          } // publishEnv;
        };
      };
    })
    (lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
      systemd.user.services.dwp-matrix-bot = lib.mkIf cfg.matrix.enable {
        Unit = {
          Description = "downwind.pro Matrix import bot";
          After = [ "network-online.target" ];
        };
        Service = {
          ExecStart = lib.escapeShellArgs command;
          Environment = lib.mapAttrsToList (k: v: "${k}=${v}") publishEnv;
          Restart = "always";
          RestartSec = 30;
        };
        Install.WantedBy = [ "default.target" ];
      };
      systemd.user.services.dwp-importer = lib.mkIf cfg.importer.enable {
        Unit = {
          Description = "downwind.pro importer (GPX to runs, for the bot and the apps)";
          After = [ "network-online.target" ];
        };
        Service = {
          ExecStart = lib.escapeShellArgs importerCommand;
          Environment = lib.mapAttrsToList (k: v: "${k}=${v}") publishEnv;
          Restart = "always";
          RestartSec = 10;
        };
        Install.WantedBy = cfg.importer.wantedBy;
      };
    })
  ]);
}
