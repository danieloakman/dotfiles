# Driverless network printing: Avahi mDNS discovery + cups-browsed auto-adds IPP Everywhere printers.
{ lib, config, ... }:
let
  cfg = config.my.programs.home-printing;
  subnets = config.my.services.open-ports.trustedSubnets;
in
{
  options.my.programs.home-printing.enable = lib.mkOption { type = lib.types.bool; default = true; description = "Discover and print to LAN IPP printers (no fixed IP; survives DHCP changes) (on by default for all Linux hosts)"; };

  config = lib.mkIf cfg.enable {
    services = {
      printing = {
        enable = true;
        browsed.enable = true;
      };
      avahi = {
        enable = true;
        nssmdns4 = true;
        # mDNS is opened below, scoped to trustedSubnets (not globally).
        openFirewall = false;
        ipv6 = false;
      };
    };

    # Replies to mDNS queries arrive on UDP 5353 (and printers advertise to it).
    networking.firewall = lib.mkIf (subnets != [ ]) {
      extraInputRules = lib.concatMapStrings
        (s: ''
          ip saddr ${s} udp dport 5353 accept comment "my.programs.home-printing mDNS"
        '')
        subnets;
      extraCommands = lib.concatMapStringsSep "\n" (s: "iptables -A nixos-fw -s ${s} -p udp --dport 5353 -j nixos-fw-accept") subnets;
      extraStopCommands = lib.concatMapStringsSep "\n" (s: "iptables -D nixos-fw -s ${s} -p udp --dport 5353 -j nixos-fw-accept || true") subnets;
    };
  };
}
