#!/usr/bin/env bash
# Run a command while holding one of N host-wide lock slots, waiting for a free one.
# Usage: slot.sh <name> <slots> <command> [args...]
set -u
name=$1 slots=$2
shift 2
[ $# -gt 0 ] || { echo "usage: $name-slot <command> [args...]" >&2; exit 64; }

# Re-entrant: a nested call runs under the slot its parent already holds.
held="${name^^}_SLOT"
[ -n "${!held:-}" ] && exec "$@"
export "$held=1"

while :; do
  for ((i = 1; i <= slots; i++)); do
    # -o: daemons left behind by the command do not keep the slot.
    # 200 means "slot busy", so a command exiting 200 is retried.
    flock -n -o -E 200 "${SLOT_LOCK_DIR:-/tmp}/$name-slot-$i.lock" "$@"
    rc=$?
    [ "$rc" -eq 200 ] || exit "$rc"
  done
  sleep 5
done
