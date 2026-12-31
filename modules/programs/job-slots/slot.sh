#!/usr/bin/env bash
# Run a command while holding one of N host-wide lock slots, waiting for a free one.
# Usage: slot.sh <name> <slots> <command> [args...]
set -u
name=$1 slots=$2
shift 2
[ $# -gt 0 ] || { echo "usage: $name-slot <command> [args...]" >&2; exit 64; }

is_ancestor() {
  local pid=$$ stat
  while [ "$pid" -gt 1 ]; do
    [ "$pid" = "$1" ] && return 0
    stat=$(<"/proc/$pid/stat") 2>/dev/null || return 1
    read -r _ pid _ <<<"${stat##*) }"
  done
  return 1
}

# Re-entrant per kind: the variable holds the holder's PID, so a process that
# merely inherited it (e.g. a daemon that outlived the holder) is still limited.
held="${name^^}_SLOT"
is_ancestor "${!held:-}" && exec "$@"

child=
forward() { kill -"$1" "$child" 2>/dev/null; }

while :; do
  for ((i = 1; i <= slots; i++)); do
    lock="${SLOT_LOCK_DIR:-/tmp}/$name-slot-$i.lock"
    # Open read-only: fs.protected_regular refuses O_CREAT on another user's file in /tmp.
    [ -e "$lock" ] || (umask 022 && : >>"$lock")
    exec 9<"$lock" || exit 73
    if flock -n 9; then
      export "$held=$$"
      # 9>&-: daemons left behind by the command do not keep the slot.
      # Background jobs ignore INT/QUIT and lose stdin unless restored.
      (trap - INT QUIT && exec "$@" 9>&-) <&0 &
      child=$!
      trap 'forward TERM' TERM
      trap 'forward HUP' HUP
      # The terminal already sends Ctrl-C to the command; just outlive it.
      trap : INT QUIT
      while :; do
        wait "$child"
        rc=$?
        kill -0 "$child" 2>/dev/null || exit "$rc"
      done
    fi
    exec 9<&-
  done
  sleep 5
done
