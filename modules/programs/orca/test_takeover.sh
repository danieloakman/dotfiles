#!/usr/bin/env bash
# takeover.sh with a stub systemctl and a fake profile lock.
set -u
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
pids=()
trap 'kill "${pids[@]}" 2>/dev/null; rm -r "$tmp"' EXIT

mkdir "$tmp/bin"
cat >"$tmp/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" show "*) echo "$STUB_STATE" ;;
  *) echo "$*" >>"$STUB_LOG" ;;
esac
STUB
chmod +x "$tmp/bin/systemctl"
export PATH="$tmp/bin:$PATH" ORCA_USER_DATA_PATH="$tmp" ORCA_TAKEOVER_POLL=0.1 STUB_LOG="$tmp/log"

fail=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else
    echo "FAIL $1: expected '$3', got '$2'"
    fail=1
  fi
}
launch() {
  : >"$STUB_LOG"
  STUB_STATE=$1 WAYLAND_DISPLAY=$2 bash "$here/takeover.sh" launch echo real "a b"
}

check "launch runs the app with its args" "$(launch active wayland-1)" "real a b"
check "launch stops a running server" "$(cat "$STUB_LOG")" "--user start orca-desktop-takeover.service"
launch inactive wayland-1 >/dev/null
check "launch leaves a stopped server alone" "$(cat "$STUB_LOG")" ""
launch active "" >/dev/null
check "launch without Wayland does not take over" "$(cat "$STUB_LOG")" ""

sleep 30 &
app=$!
pids+=("$app")
ln -sfn "host-name-$BASHPID" "$tmp/SingletonLock" # the old server
bash "$here/takeover.sh" watch &
watch=$!
pids+=("$watch")
sleep 0.3
ln -sfn "host-name-$app" "$tmp/SingletonLock"
sleep 1.5
kill -0 "$watch" 2>/dev/null
check "watch stays while the app runs" "$?" "0"
kill "$app"
wait "$app" 2>/dev/null
timeout 5 tail --pid="$watch" -f /dev/null
check "watch ends after the app quits" "$?" "0"

exit "$fail"
