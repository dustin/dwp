# Home-manager module for swell-forecast: keeps live/swell.json in the
# bucket from the PacIOOS Hawaiʻi wave model (the next ~6 days off Pauwela
# and a big-swell heads-up), as a systemd user service (Linux; it runs on
# aws1). Imported by live/hm-module.nix.
#
#   services.dwp-swell-forecast = {
#     enable = true;
#     rcloneConfig = config.my.secrets.rclone-config.extra.dwp-live.path;
#   };
{ config, lib, pkgs, ... }:
let
  cfg = config.services.dwp-swell-forecast;
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./swell-forecast ./api_record.py ];
  };
  env = pkgs.writeShellApplication {
    name = "dwp-swell-forecast";
    runtimeInputs = [ pkgs.python3 pkgs.rclone ];
    text = ''
      export SSL_CERT_FILE="''${SSL_CERT_FILE:-${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt}"
      exec python3 ${src}/swell-forecast "$@"
    '';
  };
in
{
  options.services.dwp-swell-forecast = with lib; {
    enable = mkEnableOption "live/swell.json from the PacIOOS Hawaiʻi wave model";
    every = mkOption {
      type = types.int;
      default = 3 * 3600;
      description = "Seconds between polls of PacIOOS (the model runs once a day).";
    };
    records = {
      api = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "http://127.0.0.1:8485";
        description = ''
          dwp-api's /backend listener, to keep each swell forecast in the dwp database
          (live/api_record.py, dwp #179). Null keeps nothing.
        '';
      };
      tokenFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "dwp-api's bearer token (services.dwp-api.tokenFile).";
      };
    };
    rcloneConfig = mkOption {
      type = types.str;
      description = "An rclone config with the s3 remote (RCLONE_CONFIG).";
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isLinux) {
    systemd.user.services.dwp-swell-forecast = {
      Unit = {
        Description = "downwind.pro swell forecast to live/swell.json";
        After = [ "network-online.target" ];
      };
      Service = {
        ExecStart = lib.escapeShellArgs [ (lib.getExe env) "--every" (toString cfg.every) ];
        Environment = [ "RCLONE_CONFIG=${cfg.rcloneConfig}" ]
          ++ lib.optionals (cfg.records.api != null) ([ "DWP_RECORDS_API=${cfg.records.api}" ]
          ++ lib.optional (cfg.records.tokenFile != null) "DWP_RECORDS_TOKEN_FILE=${cfg.records.tokenFile}");
        Restart = "always";
        RestartSec = 60;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
