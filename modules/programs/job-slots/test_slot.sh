#!/usr/bin/env bash
# A third concurrent caller waits, nesting does not deadlock, exit status passes through.
set -euo pipefail
slot="$(cd "$(dirname "$0")" && pwd)/slot.sh"
dir=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true; rm -r "$dir"' EXIT
export SLOT_LOCK_DIR="$dir"
unset CHROME_SLOT HEAVY_SLOT
fail() { echo "FAIL: $*" >&2; exit 1; }
run() { bash "$slot" chrome 2 "$@"; }

for n in 1 2; do
  run sh -c "touch '$dir/held$n'; while [ ! -e '$dir/release' ]; do sleep 0.1; done" &
done
for _ in $(seq 100); do [ -e "$dir/held1" ] && [ -e "$dir/held2" ] && break; sleep 0.1; done
[ -e "$dir/held1" ] && [ -e "$dir/held2" ] || fail "two callers did not both get a slot"

run sh -c "touch '$dir/third'; exit 7" &
third=$!
sleep 1
[ ! -e "$dir/third" ] || fail "third caller ran while both slots were held"

# A different limiter has its own locks.
timeout 3 bash "$slot" heavy 2 true || fail "heavy blocked by chrome"

touch "$dir/release"
rc=0
wait "$third" || rc=$?
[ -e "$dir/third" ] && [ "$rc" -eq 7 ] || fail "third caller: exit $rc, want 7"

rc=0
timeout 3 bash "$slot" chrome 1 bash "$slot" chrome 1 sh -c 'exit 3' || rc=$?
[ "$rc" -eq 3 ] || fail "nested call: exit $rc, want 3"
# Exit 200 runs once and passes through.
rc=0
timeout 8 bash "$slot" chrome 1 sh -c "echo x >>'$dir/runs'; exit 200" || rc=$?
[ "$rc" -eq 200 ] && [ "$(wc -l <"$dir/runs")" -eq 1 ] || fail "exit 200: exit $rc"

# Stdin reaches the command, and it can still be interrupted.
[ "$(echo hi | bash "$slot" chrome 1 cat)" = hi ] || fail "stdin lost"
ignored=$(bash "$slot" chrome 1 awk '/^SigIgn/ {print $2}' /proc/self/status)
(((16#$ignored & 6) == 0)) || fail "command ignores INT/QUIT"

# Poll until the given command succeeds.
await() {
  for _ in $(seq 100); do "$@" && return 0; sleep 0.1; done
  return 1
}

# A process that outlives its holder is limited again, despite the inherited variable.
# Nor does a bare CHROME_SLOT=1 skip the limit.
bash "$slot" chrome 1 sh -c "
  (while [ ! -e '$dir/go' ]; do sleep 0.1; done
   bash '$slot' chrome 1 touch '$dir/leaked') >/dev/null 2>&1 &
"
bash "$slot" chrome 1 sh -c "touch '$dir/busy'; while [ ! -e '$dir/free' ]; do sleep 0.1; done" &
holder=$!
await test -e "$dir/busy" || fail "holder did not start"
touch "$dir/go"
rc=0
CHROME_SLOT=1 timeout 1 bash "$slot" chrome 1 true || rc=$?
[ "$rc" -eq 124 ] || fail "CHROME_SLOT=1 skipped the limit"
sleep 1
[ ! -e "$dir/leaked" ] || fail "inherited variable skipped the limit"
touch "$dir/free"
wait "$holder"
await test -e "$dir/leaked" || fail "outliving process never got the slot"

# Holding one kind does not count as holding the other.
bash "$slot" heavy 1 sleep 3 &
holder=$!
sleep 0.5
rc=0
bash "$slot" chrome 1 timeout 1 bash "$slot" heavy 1 true || rc=$?
[ "$rc" -eq 124 ] || fail "chrome holder skipped the heavy limit"
wait "$holder"

# SIGTERM to the wrapper stops the command and frees the slot.
bash "$slot" chrome 1 sh -c "echo \$\$ >'$dir/pid'; exec sleep 30" &
wrapper=$!
await test -s "$dir/pid" || fail "command did not start"
kill -TERM "$wrapper"
rc=0
wait "$wrapper" || rc=$?
[ "$rc" -eq 143 ] || fail "SIGTERM: exit $rc, want 143"
! kill -0 "$(cat "$dir/pid")" 2>/dev/null || fail "command survived SIGTERM"
timeout 3 bash "$slot" chrome 1 true || fail "slot still held after SIGTERM"

# Other users can only read a lock file: that must be enough, whatever the umask.
(umask 077 && bash "$slot" perm 1 true)
[ "$(stat -c %a "$dir/perm-slot-1.lock")" = 644 ] || fail "lock file not world-readable"
chmod 444 "$dir/perm-slot-1.lock"
timeout 3 bash "$slot" perm 1 true || fail "read-only lock file unusable"
echo "job-slot tests OK"
