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
    fileset = ./swell-forecast;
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
        Environment = [ "RCLONE_CONFIG=${cfg.rcloneConfig}" ];
        Restart = "always";
        RestartSec = 60;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
