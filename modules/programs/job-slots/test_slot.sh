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
echo "job-slot tests OK"
