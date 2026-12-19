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
adb emu kill                                 # stop emulator
```

## Wireless phone

The port rotates whenever Wireless debugging is toggled, and the IP can change. Never reuse an old IP:port from docs or history.

```bash
adb devices -l        # already attached? export ANDROID_SERIAL, skip the rest
adb-connect <ip:port> # IP:port from the main Wireless debugging screen (no discovery; ask the user or read the phone)
```

If unauthorized, pair first. The pairing dialog (6-digit code) port differs from the main screen's connect port: `adb pair <ip:pair-port>`, then `adb-connect <ip:port>`.

## Emulator

`android-emulator-start <avd>` picks `-gpu host` on NVIDIA and fills `DISPLAY`, `XDG_RUNTIME_DIR`, `WAYLAND_DISPLAY`, `VK_ICD_FILENAMES` for SSH shells. It needs a live graphical session on the host. mobile-dev installs it globally on Linux; a project flake dev shell may supply its own SDK and wrappers, which take precedence on PATH.

Raw fallbacks when the wrappers are missing:

```bash
emulator -list-avds                # list AVDs
adb emu kill                       # stop the running emulator
avdmanager delete avd -n <name>    # delete an AVD
```

Akatosh: when up (wake with `wake-akatosh`), it can host the emulator over ssh, with the local adb pointed at its server (`ADB_SERVER_SOCKET=tcp:localhost:<port>` plus `ssh -L <port>:localhost:5037 akatosh`; the tunnel itself was verified). Running the emulator there over ssh has not been verified: a headless ssh start failed with "Could not start renderer", so no working recipe yet.

## Observe

After UI steps, screenshot and read the image before guessing. On crashes use `adb-log` with bounded `--lines`.

## Maestro

Flow files and runs are documented in each repo; this skill only gets the device ready.
