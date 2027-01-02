# `server-mode`: turn a Hyprland desktop host into a headless-ish compute box (displays off, no idle suspend,
# desktop daemons stopped). Run over ssh, e.g. `ssh akatosh server-mode on`.
{ pkgs, lib, config, env, ... }:
let
  serverMode = pkgs.writeShellScriptBin "server-mode" ''
    export PATH=${lib.makeBinPath (with pkgs; [ coreutils gnugrep procps systemd hyprland power-profiles-daemon util-linux ])}:$PATH
    usage() { echo "usage: server-mode [on|off|toggle|status]"; exit "''${1:-2}"; }

    action=toggle
    for a in "$@"; do
      case "$a" in
        on|off|toggle|status) action=$a ;;
        -h|--help) usage 0 ;;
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

    [ -n "$sig" ] || echo "warning: no Hyprland instance found; display and noctalia steps skipped" >&2
    hypr() { [ -n "$sig" ] && hyprctl "$@" >/dev/null; }
    dpms() {
      hypr eval "hl.config({ misc = { mouse_move_enables_dpms = $2 } })"
      hypr dispatch "hl.dsp.dpms({ action = \"$1\" })"
    }

    [ "$action" = toggle ] && { if [ -f "$state" ]; then action=off; else action=on; fi; }

    case "$action" in
      status)
        if [ -f "$state" ]; then
          echo "server-mode: on (inhibitor: $(systemctl --user is-active $unit.service))"
        else echo "server-mode: off"; fi ;;
      on)
        [ -f "$state" ] && { echo "already on"; exit 0; }
        : > "$state"
        # Start the inhibitor first so nothing can idle-suspend while the rest is torn down.
        systemd-run --user --quiet --collect --unit=$unit \
          systemd-inhibit --what=sleep:idle:handle-lid-switch --who=server-mode --why="server mode" sleep infinity
        sleep 0.5
        systemctl --user is-active --quiet $unit.service || echo "warning: sleep inhibitor failed (polkit?)" >&2
        # Without Hyprland, hyprctl prints its error on stdout.
        [ -n "$sig" ] && mouse=$(hyprctl getoption misc:mouse_move_enables_dpms 2>/dev/null | awk 'NR==1{print $2}')
        echo "mouse ''${mouse:-true}" >> "$state"
        for s in $services; do
          if systemctl --user is-active --quiet "$s.service"; then
            echo "svc $s" >> "$state"
            systemctl --user stop "$s.service"
          fi
        done
        # noctalia is not a unit; its idle manager would lock and suspend the host.
        if pkill -u "$(id -u)" -x '\.noctalia-wrapp|noctalia'; then echo "noctalia" >> "$state"; fi
        prev=$(powerprofilesctl get 2>/dev/null) && echo "profile $prev" >> "$state" \
          && powerprofilesctl set performance 2>/dev/null
        dpms off false
        echo "server mode on" ;;
      off)
        [ -f "$state" ] || { echo "already off"; exit 0; }
        systemctl --user stop $unit.service 2>/dev/null
        mouse=$(grep '^mouse ' "$state" | cut -d' ' -f2)
        dpms on "''${mouse:-true}"
        failed=$(mktemp)
        while read -r -u 3 kind val; do
          case "$kind" in
            svc) systemctl --user start "$val.service" </dev/null || echo "$kind $val" >> "$failed" ;;
            profile) powerprofilesctl set "$val" </dev/null 2>/dev/null ;;
            # Launched via Hyprland so it gets the compositor's environment, not ssh's.
            noctalia) pgrep -u "$(id -u)" -x '\.noctalia-wrapp|noctalia' >/dev/null \
              || hypr dispatch 'hl.dsp.exec_cmd("noctalia")' || echo "$kind $val" >> "$failed" ;;
          esac
        done 3< "$state"
        if [ -s "$failed" ]; then
          # Keep failed restores so `off` can be retried.
          cp "$failed" "$state"; rm -f "$failed"
          echo "some restores failed (see above); run server-mode off again" >&2; exit 1
        fi
        rm -f "$failed" "$state"
        echo "server mode off" ;;
    esac
  '';
in
{
  config = lib.mkIf config.my.desktop.hyprland.enable {
    environment.systemPackages = [ serverMode ];
    home-manager.users.${env.user}.xdg.desktopEntries.server-mode = {
      name = "Server Mode";
      comment = "Toggle server mode (displays off, no idle suspend)";
      exec = "server-mode toggle";
      categories = [ "System" ];
      icon = "preferences-system-power";
    };
    # Lets the user's transient (non-session) systemd unit hold a sleep/lid inhibitor; polkit denies it by default.
    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (subject.user == "${env.user}" && /^org\.freedesktop\.login1\.inhibit-(block-sleep|handle-lid-switch)$/.test(action.id))
          return polkit.Result.YES;
      });
    '';
  };
}
