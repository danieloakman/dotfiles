# Host-wide limiters on PATH for every repo: `chrome-slot` (browser runs) and
# `heavy-slot` (builds/tests). Separate lock files, so neither blocks the other.
{ pkgs, lib, ... }:
let
  # Mara: 12 threads, 31 GB, no swap. Two heavy builds can each fill the CPU
  # (load ~24), which is survivable; unbounded ones reached 40.
  slots = { chrome = 2; heavy = 2; };

  slot = name: count: pkgs.writeShellScriptBin "${name}-slot" ''
    exec ${pkgs.bash}/bin/bash ${./job-slots/slot.sh} ${name} ${toString count} "$@"
  '';
in
{
  environment.systemPackages = lib.mapAttrsToList slot slots;

  # Root-owned (same owner as /tmp) so every user can open them, even under
  # fs.protected_regular; `x` keeps tmp cleanup from replacing a held lock.
  systemd.tmpfiles.rules = lib.concatLists (lib.mapAttrsToList
    (name: count: lib.concatMap
      (i:
        let lock = "/tmp/${name}-slot-${toString i}.lock";
        in [ "f ${lock} 0666 root root -" "x ${lock}" ])
      (lib.range 1 count))
    slots);
}
