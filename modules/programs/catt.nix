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
  subnets = config.my.services.open-ports.trustedSubnets;
in
{
  options.my.programs.catt = {
    enable = lib.mkEnableOption "Install catt (Cast All The Things / Chromecast CLI) via home-manager";

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Allow inbound UDP 5353 (mDNS) from `my.services.open-ports.trustedSubnets`
        only, so catt/zeroconf can discover Chromecasts on the home LAN.
        catt does its own mDNS (no avahi daemon). Local-file casting needs an
        inbound ephemeral HTTP port that this module does not open; URL casts and
        `catt -d <ip>` work without it.
      '';
    };
  };

  config = lib.mkIf cfg.enable (env.selectPlatform {
    any = {
      home-manager.users.${env.user}.home.packages = [ pkgs.catt ];
    };
    linux = lib.mkIf (cfg.openFirewall && subnets != [ ]) {
      networking.firewall = {
        extraInputRules = lib.concatMapStrings
          (s: ''
            ip saddr ${s} udp dport 5353 accept comment "my.programs.catt mDNS"
          '')
          subnets;
        extraCommands = lib.concatMapStringsSep "\n"
          (s: "iptables -A nixos-fw -s ${s} -p udp --dport 5353 -j nixos-fw-accept")
          subnets;
        extraStopCommands = lib.concatMapStringsSep "\n"
          (s: "iptables -D nixos-fw -s ${s} -p udp --dport 5353 -j nixos-fw-accept || true")
          subnets;
      };
    };
  });
}
