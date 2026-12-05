# catt — Cast All The Things (Chromecast CLI).
# https://github.com/skorokithakis/catt
{ lib
, pkgs
, config
, env
, ...
}:
let
  cfg = config.my.programs.catt;
in
{
  options.my.programs.catt = {
    enable = lib.mkEnableOption "Install catt (Cast All The Things / Chromecast CLI) via home-manager";

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Allow inbound UDP 5353 (mDNS) so catt/zeroconf can discover Chromecasts on the LAN.
        catt does its own mDNS (no avahi daemon). Local-file casting still opens an
        ephemeral HTTP port that is not covered here — prefer URL casts, or target a
        device by IP with `catt -d <ip>`, when the LAN firewall blocks that server.
      '';
    };
  };

  config = lib.mkIf cfg.enable (env.selectPlatform {
    any = {
      home-manager.users.${env.user}.home.packages = [ pkgs.catt ];
    };
    linux = {
      networking.firewall.allowedUDPPorts = lib.mkIf cfg.openFirewall [ 5353 ];
    };
  });
}
