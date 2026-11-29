# OSC 52 clipboard shims for headless hosts (no DISPLAY/WAYLAND_DISPLAY).
# xclip / wl-copy / pbcopy keep using the real tool when a display exists;
# otherwise the copy is sent to the terminal as an OSC 52 escape so the
# client (e.g. Orca on akatosh) sets its own clipboard.
{ config, lib, pkgs, env, ... }:
let
  cfg = config.my.programs.clipboard;

  osc52 = pkgs.writeShellScriptBin "osc52-copy" ''
    # Read stdin (or args) and emit OSC 52 to the controlling terminal.
    if [ "$#" -gt 0 ]; then data="$*"; else data="$(${pkgs.coreutils}/bin/cat; printf x)"; data="''${data%x}"; fi
    b64="$(printf %s "$data" | ${pkgs.coreutils}/bin/base64 -w0)"
    # tmux (set-clipboard on) and zellij forward raw OSC 52 to the outer terminal.
    if ! { printf '\033]52;c;%s\a' "$b64" > /dev/tty; } 2>/dev/null; then
      echo "osc52-copy: no controlling terminal; cannot copy" >&2
      exit 1
    fi
  '';

  headless = ''[ -z "$DISPLAY" ] && [ -z "$WAYLAND_DISPLAY" ]'';

  xclip = pkgs.writeShellScriptBin "xclip" ''
    if ${headless}; then
      for a in "$@"; do
        case "$a" in -o|-out|-version|-help|-h) exec ${pkgs.xclip}/bin/xclip "$@";; esac
      done
      exec ${osc52}/bin/osc52-copy
    fi
    exec ${pkgs.xclip}/bin/xclip "$@"
  '';

  wl-copy = pkgs.writeShellScriptBin "wl-copy" ''
    if ${headless}; then
      for a in "$@"; do
        case "$a" in -c|--clear|-h|--help|-v|--version) exec ${pkgs.wl-clipboard}/bin/wl-copy "$@";; esac
      done
      args=()
      for a in "$@"; do case "$a" in -*) ;; *) args+=("$a");; esac; done
      exec ${osc52}/bin/osc52-copy "''${args[@]}"
    fi
    exec ${pkgs.wl-clipboard}/bin/wl-copy "$@"
  '';

  pbcopy = pkgs.writeShellScriptBin "pbcopy" ''
    if ${headless}; then exec ${osc52}/bin/osc52-copy; fi
    exec ${pkgs.xclip}/bin/xclip -selection clipboard "$@"
  '';
in
{
  options.my.programs.clipboard.enable = lib.mkEnableOption "OSC 52 fallback clipboard shims (xclip, wl-copy, pbcopy) and terminal clipboard config.";

  config = lib.mkIf cfg.enable {
    home-manager.users.${env.user} = {
      home.packages = [ (lib.hiPrio xclip) (lib.hiPrio wl-copy) pbcopy osc52 ];
      programs.tmux.extraConfig = ''
        # Forward OSC 52 from panes/apps to the outer terminal.
        set -g set-clipboard on
        set -g allow-passthrough on
      '';
    };
  };
}
