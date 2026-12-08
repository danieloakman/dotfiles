# Driverless network printing: Avahi mDNS + a dnssd:// queue for the home Canon (IPP Everywhere, IP-independent).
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
        # Default-on; its implicitclass queues fail ("No suitable destination host").
        browsed.enable = false;
      };
      avahi = {
        enable = true;
        nssmdns4 = true;
        # mDNS is opened below, scoped to trustedSubnets (not globally).
        openFirewall = false;
        ipv6 = false;
      };
    };

    # cups-browsed's implicitclass queues failed ("No suitable destination host"), so use a
    # dnssd:// URI: cups resolves the mDNS name per job, so DHCP IP changes don't matter.
    hardware.printers = {
      ensurePrinters = [{
        name = "Canon_TS3400";
        deviceUri = "dnssd://Canon%20TS3400%20series._ipp._tcp.local/?uuid=00000000-0000-1000-8000-0018b763df93";
        model = "everywhere";
      }];
      ensureDefaultPrinter = "Canon_TS3400";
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
