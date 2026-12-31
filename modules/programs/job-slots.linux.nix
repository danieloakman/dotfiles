# Host-wide limiters on PATH for every repo: `chrome-slot` (browser runs) and
# `heavy-slot` (builds/tests). Separate lock files, so neither blocks the other.
{ pkgs, ... }:
let
  slot = name: slots: pkgs.writeShellScriptBin "${name}-slot" ''
    exec ${pkgs.bash}/bin/bash ${./job-slots/slot.sh} ${name} ${toString slots} "$@"
  '';
in
{
  environment.systemPackages = [
    (slot "chrome" 2)
    # Mara: 12 threads, 31 GB, no swap. Two builds can each fill the CPU
    # (load ~24), which is survivable; unbounded ones reached 40.
    (slot "heavy" 2)
  ];
}
