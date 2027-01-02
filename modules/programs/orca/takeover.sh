#!/usr/bin/env bash
# Desktop Orca takeover of the server-mode runtime. Both share one profile and
# Orca's single-instance lock, so only one can run.
#   takeover.sh launch <real orca-ide> [args...]
#   takeover.sh watch   (ExecStart of orca-desktop-takeover.service)
set -u

lock=${ORCA_USER_DATA_PATH:-$HOME/.config/orca}/SingletonLock
poll=${ORCA_TAKEOVER_POLL:-1}

# PID holding the profile lock (a "<host>-<pid>" symlink), if alive.
holder() {
  local target pid
  target=$(readlink "$lock" 2>/dev/null) || return 0
  pid=${target##*-}
  kill -0 "$pid" 2>/dev/null && echo "$pid"
}

case ${1:-} in
  launch)
    real=$2
    shift 2
    # Agent terminals only have the Xvfb DISPLAY, so they never take over.
    if [ -n "${WAYLAND_DISPLAY:-}" ]; then
      case $(systemctl --user show -p ActiveState --value orca-serve.service) in
        active | activating | reloading)
          if systemctl --user start orca-desktop-takeover.service; then
            for _ in $(seq 150); do
              [ -z "$(holder)" ] && break
              sleep 0.1
            done
          else
            echo "orca-ide: could not stop orca-serve" >&2
          fi
          ;;
      esac
    fi
    exec "$real" "$@"
    ;;
  watch)
    old=$(holder)
    running() {
      local pid
      pid=$(holder)
      [ -n "$pid" ] && [ "$pid" != "$old" ]
    }
    for _ in $(seq 60); do
      running && break
      sleep "$poll"
    done
    # Several misses in a row, so an app relaunch does not count as quitting.
    misses=0
    while [ "$misses" -lt 5 ]; do
      if running; then misses=0; else misses=$((misses + 1)); fi
      sleep "$poll"
    done
    ;;
  *)
    echo "usage: takeover.sh launch <orca-ide> [args...] | watch" >&2
    exit 2
    ;;
esac
