# Fail fast when a Nix remote builder is powered off or unreachable.
# nix-daemon runs as root, so it reads /etc/ssh/ssh_config, not the user's
# ~/.ssh/config (files/home/.ssh/config already times out interactive SSH).
{ config, lib, ... }:
let
  hostNames = lib.unique (map (machine: machine.hostName) config.nix.buildMachines);
in
{
  config = lib.mkIf (hostNames != [ ]) {
    programs.ssh.extraConfig = ''
      # Hosts from nix.buildMachines. A short ConnectTimeout lets Nix fall
      # back to a local build instead of waiting on SSH's default TCP timeout.
      Host ${lib.concatStringsSep " " hostNames}
        ConnectTimeout 3
        ServerAliveInterval 5
        ServerAliveCountMax 3
    '';
  };
}
