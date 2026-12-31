---
name: adb
description: >-
  Drive an Android phone (USB or wireless) or emulator over adb. Use when
  testing an Android app or controlling a device or emulator on-device.
---

# adb

Use raw `adb` for most things. Wrappers below only where they save calls. All honor `ANDROID_SERIAL` when several devices are attached.

## Wrappers

```bash
adb-info                          # serial, model, android, battery, screen, keyguard, foreground
adb-unlock [pin]                  # wake + PIN (arg or $ADB_PIN); no-op if unlocked
adb-launch <pkg|pkg/.Act|https://…>   # launcher / component / VIEW intent
adb-log <pkg> [--follow] [--lines N]  # logcat for the pkg PID (default 200 lines)
adb-grant <pkg> CAMERA RECORD_AUDIO   # short names -> android.permission.*
adb-connect <host:port>           # connect + verify (no mdns discovery in packaged adb)
android-emulator-create <avd> <device-id>
android-emulator-start <avd> [emulator args]
```

PIN comes from the user or `ADB_PIN` for the run. Never hardcode or commit it.

## Raw adb

```bash
adb exec-out screencap -p > /tmp/shot.png    # then read the image
adb shell pm clear <pkg>
adb shell input keyevent KEYCODE_SLEEP       # lock
adb shell settings put global stay_on_while_plugged_in 7   # stay awake (0 = off)
adb install -r app.apk | uninstall | push | pull | reboot
adb shell input tap|swipe|text|keyevent ...
```

## Wireless phone

The port rotates whenever Wireless debugging is toggled, and the IP can change. Never reuse an old IP:port from docs or history.

```bash
adb devices -l        # already attached? export ANDROID_SERIAL, skip the rest
adb-connect <ip:port> # IP:port from the main Wireless debugging screen (no discovery; ask the user or read the phone)
```

If unauthorized, pair first. The pairing dialog (6-digit code) port differs from the main screen's connect port: `adb pair <ip:pair-port>`, then `adb-connect <ip:port>`.

## Emulator

`android-emulator-start <avd>` picks `-gpu host` on NVIDIA and fills `DISPLAY`, `XDG_RUNTIME_DIR`, `WAYLAND_DISPLAY`, `VK_ICD_FILENAMES`, plus `LD_LIBRARY_PATH` (libglvnd for `libGL.so.1`, `/run/opengl-driver/lib`) for SSH shells. mobile-dev installs it globally on Linux; a project flake dev shell may supply its own SDK and wrappers, which take precedence on PATH.

Raw emulator commands (replace the dropped list/stop/delete wrappers):

```bash
emulator -list-avds                # list AVDs
adb emu kill                       # stop the running emulator
avdmanager delete avd -n <name>    # delete an AVD
```

### Akatosh over ssh (verified, headless, NVIDIA GPU)

Akatosh (wake with `wake-akatosh`) hosts the emulator; drive it from another machine through an ssh tunnel to its adb server. Only AVD there is `main`.

```bash
# On Akatosh (ssh dano@akatosh.dinosaur-crocodile.ts.net). Detach so it outlives the shell:
setsid nohup android-emulator-start main -no-window -no-snapshot -no-audio >/tmp/emu.log 2>&1 </dev/null &
# Elsewhere: tunnel adb, then use it normally
ssh -f -N -L 15037:127.0.0.1:5037 dano@akatosh.dinosaur-crocodile.ts.net
export ADB_SERVER_SOCKET=tcp:127.0.0.1:15037
adb wait-for-device; until [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = 1 ]; do sleep 5; done
adb exec-out screencap -p > /tmp/shot.png
adb emu kill                              # stop
```

Notes:
- Always pass `-no-window` over ssh. Boot takes about a minute; GLES reports the NVIDIA GPU.
- Root cause of the old "Can't initialize RenderLib ... Could not start renderer (Error: -2)" ("Could not query GLX version" in `-verbose`): `libGL.so.1` was on no library path, so the emulator could not init GLX. The wrapper now sets `LD_LIBRARY_PATH`. For a raw `emulator` (no wrapper) set `LD_LIBRARY_PATH=<libglvnd>/lib:/run/opengl-driver/lib` yourself.
- A failed renderer start leaves an orphan `qemu-system-x86_64-headless` running: no adb registration, only random `::1` ports, and a later start says "Another emulator is still running". It ignores SIGTERM; `kill -9` it (find with `pgrep qemu-system`; do not `pkill -f` from an ssh command, it matches itself).

## Observe

After UI steps, screenshot and read the image before guessing. On crashes use `adb-log` with bounded `--lines`.

### UI dump (controls and tap points)

Run as one block. It deletes the old dumps first: a failed dump can leave the previous `/sdcard/ui.xml`, so a pull returns stale UI.

```bash
rm -f /tmp/ui.xml
if ! adb shell rm -f /sdcard/ui.xml; then
  echo 'OLD DUMP NOT REMOVED: nothing dumped or pulled'
else
adb shell uiautomator dump /sdcard/ui.xml 2>&1 | grep 'dumped to' &&
adb pull /sdcard/ui.xml /tmp/ui.xml >/dev/null &&
size=$(adb shell wm size) &&
python3 -I - /tmp/ui.xml "$size" <<'EOF' || echo 'DUMP FAILED: screenshot instead'
import re, sys, xml.etree.ElementTree as ET

def label(n):
    return n.get('text') or n.get('content-desc') or n.get('resource-id')

root = ET.parse(sys.argv[1]).getroot()
# last match: an "Override size" follows the physical one
w, h = map(int, re.findall(r'(\d+)x(\d+)', sys.argv[2])[-1])
if root.get('rotation') in ('1', '3'):  # wm size ignores rotation
    w, h = h, w

rows = []
for n in root.iter('node'):
    tap = 'true' in (n.get('clickable'), n.get('long-clickable'))
    if not (tap or label(n)):
        continue
    box = [int(v) for v in re.findall(r'-?\d+', n.get('bounds'))]
    x1, y1, x2, y2 = box
    if x2 <= x1 or y2 <= y1 or not (0 <= (x1 + x2) // 2 < w and 0 <= (y1 + y2) // 2 < h):
        continue
    name = label(n) or next(filter(None, map(label, n.iter('node'))), None)
    rows.append((n, box, name, tap))

for i, (n, (x1, y1, x2, y2), name, tap) in enumerate(rows):
    over = [j for j, (m, (a, b, c, d), _, _) in enumerate(rows)
            if i != j and x1 < c and a < x2 and y1 < d and b < y2
            and m not in n.iter() and n not in m.iter()]
    print(i, repr(name) if name else 'NO-LABEL', (x1 + x2) // 2, (y1 + y2) // 2,
          'tap' if tap else '-', f'OVERLAPS {over}' if over else '')
EOF
fi
```

Rows are `index label x y tap|- [OVERLAPS]`; tap with `adb shell input tap x y`.

Screenshot (`adb exec-out screencap -p > /tmp/shot.png`) and read it when:
- The old dump cannot be removed (check the device connection).
- The dump fails, e.g. `could not get idle state` while spinners move. Never reuse an older xml.
- A control is `NO-LABEL` (icon-only retry or selection-bar buttons have no text, content-desc or resource-id).
- Controls overlap: the centre of one can hit the other (a floating dev-tools button over "Add media" opens the dev menu). Tap a visibly uncovered point.

The dump can also omit visible content (e.g. a "Refreshing" banner). Tell repeated ids (`feed-item`) apart by position. A `-` row may still be tappable (some tiles are not flagged clickable).

## Maestro

Flow files and runs are documented in each repo; this skill only gets the device ready.
