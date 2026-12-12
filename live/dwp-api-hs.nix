# Home-manager module for the Haskell dwp-api (api/), to run next to the
# Python one and compare: its own port and its own copy of the log, with no
# MQTT and no push keys, so it never adds a went, sends a notification or
# talks to the bot a second time. Each start copies the Python server's log
# afresh (sqlite3 .backup), so restart it to compare against now.
#
#   services.dwp-api-hs.enable = true;   # 127.0.0.1:8494, beside dwp-api
#
# Then, on the host:
#   diff <(curl -s 127.0.0.1:8484/public/live | jq -S 'del(.now)') \
#        <(curl -s 127.0.0.1:8494/public/live | jq -S 'del(.now)')
#
# Nothing reaches it from outside: haproxy still sends everything to 8484.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.dwp-api-hs;
  python = config.services.dwp-api;
  src = lib.fileset.toSource {
    root = ../api;
    fileset = lib.fileset.unions [ ../api/dwp-api.cabal ../api/README.md ../api/src ../api/app ../api/test ];
  };
  # the tests run in GitHub CI (.github/workflows/haskell-api.yml)
  package = pkgs.haskell.lib.justStaticExecutables
    (pkgs.haskell.lib.dontCheck (pkgs.haskellPackages.callCabal2nix "dwp-api" src { }));
  copy = "${cfg.stateDir}/events.sqlite";
  start = pkgs.writeShellApplication {
    name = "dwp-api-hs";
    runtimeInputs = [ pkgs.sqlite package ];
    text = ''
      mkdir -p ${lib.escapeShellArg cfg.stateDir}
      rm -f ${lib.escapeShellArg copy} ${lib.escapeShellArg copy}-wal ${lib.escapeShellArg copy}-shm
      sqlite3 ${lib.escapeShellArg "${python.stateDir}/events.sqlite"} ".backup '${copy}'"
      export DWP_API_DB=${lib.escapeShellArg copy}
      export DWP_API_LISTEN=${lib.escapeShellArg cfg.listen}
      ${lib.optionalString (python.tokenFile != null) "export DWP_API_TOKEN_FILE=${lib.escapeShellArg python.tokenFile}"}
      exec dwp-api
    '';
  };
in
{
  options.services.dwp-api-hs = with lib; {
    enable = mkEnableOption "the Haskell dwp-api, beside the Python one, on a copy of its log";
    listen = mkOption {
      type = types.str;
      default = "127.0.0.1:8494";
      description = "HOST:PORT. /public, /app and (with dwp-api's token) /backend all answer here.";
    };
    stateDir = mkOption {
      type = types.str;
      default = "${config.xdg.stateHome}/dwp-api-hs";
      description = "Where its copy of the log lives.";
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isLinux) {
    systemd.user.services.dwp-api-hs = {
      Unit = {
        Description = "downwind.pro API in Haskell, beside dwp-api for comparison";
        After = [ "dwp-api.service" ];
      };
      Service = {
        ExecStart = lib.getExe start;
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
