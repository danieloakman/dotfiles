# `server-mode`: turn a Hyprland desktop host into a headless-ish compute box (displays off, no idle suspend,
# desktop daemons stopped). Run over ssh, e.g. `ssh akatosh server-mode -y`.
{ pkgs, lib, config, ... }:
let
  serverMode = pkgs.writeShellScriptBin "server-mode" ''
    export PATH=${lib.makeBinPath (with pkgs; [ coreutils gnugrep procps systemd hyprland power-profiles-daemon ])}:$PATH
    usage() { echo "usage: server-mode [on|off|status] [-y]"; exit 2; }

    action=on; yes=0
    for a in "$@"; do
      case "$a" in
        on|off|status) action=$a ;;
        -y|--yes) yes=1 ;;
        *) usage ;;
      esac
    done

    export XDG_RUNTIME_DIR=''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
    state=$XDG_RUNTIME_DIR/server-mode.state
    unit=server-mode-inhibit
    # User services only needed for an interactive desktop.
    services="hypridle hyprpaper superwhisper nm-applet tailscale-systray playerctld cliphist cliphist-images"

    # Pick up the running Hyprland session (works from ssh).
    sig=$(ls -t "$XDG_RUNTIME_DIR/hypr" 2>/dev/null | head -n1)
    [ -n "$sig" ] && export HYPRLAND_INSTANCE_SIGNATURE=$sig
    wl=$(ls "$XDG_RUNTIME_DIR" 2>/dev/null | grep -E '^wayland-[0-9]+$' | head -n1)
    [ -n "$wl" ] && export WAYLAND_DISPLAY=$wl

    hypr() { [ -n "$sig" ] && hyprctl "$@" >/dev/null 2>&1; }
    dpms() {
      hypr eval "hl.config({ misc = { mouse_move_enables_dpms = $2 } })"
      hypr dispatch "hl.dsp.dpms({ action = \"$1\" })"
    }

    confirm() {
      [ "$yes" = 1 ] && return 0
      [ -t 0 ] || { echo "not a tty; pass -y" >&2; exit 1; }
      read -r -p "$1 [y/N] " r
      [ "$r" = y ] || [ "$r" = Y ] || { echo aborted; exit 1; }
    }

    case "$action" in
      status)
        if [ -f "$state" ]; then echo "server-mode: on"; else echo "server-mode: off"; fi ;;
      on)
        [ -f "$state" ] && { echo "already on"; exit 0; }
        confirm "Enter server mode (displays off, desktop daemons stopped, no idle suspend)?"
        : > "$state"
        for s in $services; do
          if systemctl --user is-active --quiet "$s.service"; then
            echo "svc $s" >> "$state"
            systemctl --user stop "$s.service"
          fi
        done
        # noctalia is not a unit; its idle manager would lock and suspend the host.
        if pkill -x .noctalia-wrapp; then echo "noctalia" >> "$state"; fi
        prev=$(powerprofilesctl get 2>/dev/null) && echo "profile $prev" >> "$state" \
          && powerprofilesctl set performance 2>/dev/null
        systemd-run --user --quiet --unit=$unit \
          systemd-inhibit --what=sleep:idle:handle-lid-switch --who=server-mode --why="server mode" sleep infinity
        dpms off false
        echo "server mode on" ;;
      off)
        [ -f "$state" ] || { echo "already off"; exit 0; }
        confirm "Leave server mode (displays on, desktop daemons restarted)?"
        systemctl --user stop $unit.service 2>/dev/null
        dpms on true
        while read -r kind val; do
          case "$kind" in
            svc) systemctl --user start "$val.service" ;;
            profile) powerprofilesctl set "$val" 2>/dev/null ;;
            noctalia) setsid -f noctalia >/dev/null 2>&1 ;;
          esac
        done < "$state"
        rm -f "$state"
        echo "server mode off" ;;
    esac
  '';
in
{
  config = lib.mkIf config.my.desktop.hyprland.enable {
    environment.systemPackages = [ serverMode ];
  };
}
