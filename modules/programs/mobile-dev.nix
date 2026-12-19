# Development stuff for mobile dev:
{ config, env, pkgs, android-nixpkgs, lib, system, ... }:
let
  cfg = config.my.programs.mobile-dev;
  adbGroup = "adbusers";
  # USB ADB ACL: systemd uaccess alone needs a logind seat; agents/SSH often have none.
  usbEnabled = cfg.usb.enable || cfg.enable;
  adbSkill = ./mobile-dev/adb;

  # Shared by adb-* wrappers. Escaping is for Nix indented strings.
  adbSetup = ''
    # Optional: ANDROID_SERIAL=<serial> when multiple devices are attached.
    adb_args=()
    if [[ -n "''${ANDROID_SERIAL:-}" ]]; then
      adb_args+=(-s "$ANDROID_SERIAL")
    fi
    adb() { command adb "''${adb_args[@]}" "$@"; }
    # Bounded wait: adb is a function here, so call the binary directly for timeout.
    if ! timeout "''${ADB_WAIT_TIMEOUT:-10}" "$(command -v adb)" "''${adb_args[@]}" wait-for-device; then
      echo "no adb device attached (adb devices -l; adb-connect <host:port> for wireless)" >&2
      exit 1
    fi
  '';
in
{
  options.my.programs.mobile-dev = {
    enable = lib.mkEnableOption "Enable mobile development tools, such as android development tools, android studio, emulator scripts, etc.";
    usb.enable = lib.mkEnableOption ''
      Physical USB ADB access (adbusers + udev MODE). Enough for seatless/agent hosts
      when project flakes supply the Android SDK; implied by mobile-dev.enable on Linux
    '';
    android-version = lib.mkOption {
      type = lib.types.str;
      default = "36";
      description = "The major android version to download the sdk and other tools for.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf usbEnabled (env.selectPlatform {
      darwin = { }; # USB udev is Linux-only; Darwin uses macOS device permissions
      linux =
        let
          androidAdbUnlock = pkgs.writeShellApplication {
            name = "adb-unlock";
            runtimeInputs = [ pkgs.android-tools pkgs.gnugrep pkgs.coreutils ];
            text = ''
              set -euo pipefail
              # Usage: adb-unlock [pin]   (default: $ADB_PIN)

              pin="''${1:-''${ADB_PIN:-}}"
              if [[ -z "$pin" ]]; then
                echo "usage: adb-unlock <pin> (or set ADB_PIN)" >&2
                exit 1
              fi
              if [[ ! "$pin" =~ ^[0-9]+$ ]]; then
                echo "adb-unlock: PIN must be digits only" >&2
                exit 1
              fi

              ${adbSetup}

              adb shell input keyevent KEYCODE_WAKEUP >/dev/null
              sleep 0.4

              if adb shell dumpsys window 2>/dev/null | grep -q 'isKeyguardShowing=false'; then
                echo "adb-unlock: already unlocked"
                exit 0
              fi

              # Reveal PIN pad (works for swipe → PIN on most Samsung/AOSP lockscreens)
              adb shell input swipe 540 2000 540 800 300 >/dev/null
              sleep 0.5

              # Digit keyevents are more reliable on the keyguard than `input text`
              i=0
              while [[ $i -lt ''${#pin} ]]; do
                d="''${pin:$i:1}"
                adb shell input keyevent $((7 + d)) >/dev/null
                i=$((i + 1))
              done
              adb shell input keyevent KEYCODE_ENTER >/dev/null
              sleep 0.6

              if adb shell dumpsys window 2>/dev/null | grep -q 'isKeyguardShowing=false'; then
                echo "adb-unlock: unlocked"
                exit 0
              fi
              echo "adb-unlock: keyguard still showing (wrong PIN or UI changed)" >&2
              exit 1
            '';
          };

          androidAdbInfo = pkgs.writeShellApplication {
            name = "adb-info";
            runtimeInputs = [ pkgs.android-tools pkgs.gnugrep pkgs.coreutils pkgs.gawk ];
            text = ''
              set -euo pipefail
              # Usage: adb-info

              ${adbSetup}

              serial="$(adb get-serialno 2>/dev/null || true)"
              model="$(adb shell getprop ro.product.model 2>/dev/null | tr -d '\r' || true)"
              release="$(adb shell getprop ro.build.version.release 2>/dev/null | tr -d '\r' || true)"
              sdk="$(adb shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r' || true)"
              battery="$(adb shell dumpsys battery 2>/dev/null | awk -F': ' '/level:/{print $2; exit}' | tr -d '\r' || true)"
              screen_on="$(adb shell dumpsys power 2>/dev/null | awk '/mHoldingDisplaySuspendBlocker=/{print $1; exit}' | tr -d '\r' || true)"
              if [[ "$screen_on" == *true* ]]; then
                screen="on"
              else
                screen="off"
              fi
              if adb shell dumpsys window 2>/dev/null | grep -q 'isKeyguardShowing=false'; then
                keyguard="unlocked"
              else
                keyguard="locked"
              fi
              fg="$(adb shell dumpsys activity activities 2>/dev/null \
                | awk '/mResumedActivity|topResumedActivity/{print; exit}' \
                | tr -d '\r' || true)"
              if [[ -z "$fg" ]]; then
                fg="unknown"
              fi

              echo "serial=$serial"
              echo "model=$model"
              echo "android=$release sdk=$sdk"
              echo "battery=''${battery:-unknown}%"
              echo "screen=$screen"
              echo "keyguard=$keyguard"
              echo "foreground=$fg"
            '';
          };

          androidAdbLaunch = pkgs.writeShellApplication {
            name = "adb-launch";
            runtimeInputs = [ pkgs.android-tools pkgs.coreutils ];
            text = ''
              set -euo pipefail
              # Usage: adb-launch <package|component|uri>
              #   package   → launcher activity via monkey
              #   pkg/.Act  → am start -n
              #   https://… → VIEW intent

              if [[ $# -lt 1 ]]; then
                echo "usage: adb-launch <package|component|uri>" >&2
                exit 1
              fi
              target="$1"

              ${adbSetup}

              if [[ "$target" == *"://"* ]]; then
                adb shell am start -a android.intent.action.VIEW -d "$target" >/dev/null
                echo "adb-launch: opened $target"
              elif [[ "$target" == */* ]]; then
                adb shell am start -n "$target" >/dev/null
                echo "adb-launch: started $target"
              else
                adb shell monkey -p "$target" -c android.intent.category.LAUNCHER 1 >/dev/null
                echo "adb-launch: launched $target"
              fi
            '';
          };

          androidAdbLog = pkgs.writeShellApplication {
            name = "adb-log";
            runtimeInputs = [ pkgs.android-tools pkgs.coreutils ];
            text = ''
              set -euo pipefail
              # Usage: adb-log <package> [--follow] [--lines N]
              # Default: dump last 200 lines for the package's PID (or all -d if not running).

              if [[ $# -lt 1 ]]; then
                echo "usage: adb-log <package> [--follow] [--lines N]" >&2
                exit 1
              fi
              pkg="$1"
              shift
              follow=0
              lines=200
              while [[ $# -gt 0 ]]; do
                case "$1" in
                  --follow) follow=1; shift ;;
                  --lines)
                    if [[ $# -lt 2 ]]; then
                      echo "adb-log: --lines needs a value" >&2
                      exit 1
                    fi
                    lines="$2"
                    shift 2
                    ;;
                  *)
                    echo "usage: adb-log <package> [--follow] [--lines N]" >&2
                    exit 1
                    ;;
                esac
              done

              ${adbSetup}

              pid="$(adb shell pidof -s "$pkg" 2>/dev/null | tr -d '\r' || true)"
              if [[ -n "$pid" ]]; then
                if [[ "$follow" -eq 1 ]]; then
                  adb logcat --pid="$pid"
                else
                  adb logcat -d --pid="$pid" -t "$lines"
                fi
              else
                echo "adb-log: $pkg not running; dumping unfiltered buffer (-t $lines)" >&2
                if [[ "$follow" -eq 1 ]]; then
                  adb logcat
                else
                  adb logcat -d -t "$lines"
                fi
              fi
            '';
          };

          androidAdbGrant = pkgs.writeShellApplication {
            name = "adb-grant";
            runtimeInputs = [ pkgs.android-tools pkgs.coreutils ];
            text = ''
              set -euo pipefail
              # Usage: adb-grant <package> <permission...>
              # Short names (CAMERA) expand to android.permission.CAMERA.
              # Pass android.permission.* (or other namespaces) unchanged.

              if [[ $# -lt 2 ]]; then
                echo "usage: adb-grant <package> <permission...>" >&2
                exit 1
              fi
              pkg="$1"
              shift

              ${adbSetup}

              for raw in "$@"; do
                if [[ "$raw" == *.* ]]; then
                  perm="$raw"
                else
                  perm="android.permission.$raw"
                fi
                adb shell pm grant "$pkg" "$perm"
                echo "adb-grant: $pkg ← $perm"
              done
            '';
          };

          androidAdbConnect = pkgs.writeShellApplication {
            name = "adb-connect";
            runtimeInputs = [ pkgs.android-tools pkgs.gnugrep pkgs.gawk pkgs.coreutils ];
            text = ''
              set -euo pipefail
              # Usage: adb-connect [host:port]
              # Needs host:port from the phone's Wireless debugging screen (the port
              # rotates on toggle and the LAN IP can change, so never reuse an old one).
              # The packaged adb has no mdns support, so there is no discovery.
              # Connects, verifies it attached, prints the serial to export.

              if [[ $# -lt 1 ]]; then
                echo "usage: adb-connect <host:port> (from the phone's Wireless debugging screen)" >&2
                echo "currently attached:" >&2
                adb devices -l >&2
                exit 1
              fi
              target="$1"

              # No adbSetup here: that waits-for-device, but there's no device to wait
              # for until this connects one.
              adb connect "$target"

              line="$(adb devices -l | grep -F "$target" || true)"
              serial="$(awk '{print $1}' <<< "$line")"
              state="$(awk '{print $2}' <<< "$line")"

              if [[ "$state" == "unauthorized" ]]; then
                echo "adb-connect: $target is unauthorized; pair first: adb pair <host:pair-port>" >&2
                exit 1
              elif [[ "$state" != "device" ]]; then
                echo "adb-connect: $target did not attach as a device (state: '$state'; offline or port rotated)" >&2
                exit 1
              fi

              echo "adb-connect: connected $serial"
              echo "export ANDROID_SERIAL=$serial"
            '';
          };

          androidAdbPackages = [
            pkgs.android-tools
            androidAdbUnlock
            androidAdbInfo
            androidAdbLaunch
            androidAdbLog
            androidAdbGrant
            androidAdbConnect
          ];
        in
        {
          environment.systemPackages = androidAdbPackages;

          my.programs.agents.skill-dirs.adb = lib.mkIf config.my.programs.agents.enable adbSkill;

          my.programs.agents.sandbox.extra-allowed-packages = lib.mkIf config.my.programs.agents.enable (
            lib.mkAfter androidAdbPackages
          );

          users.groups.${adbGroup} = { };
          users.users.${env.user}.extraGroups = [ adbGroup ];
          # After systemd sets ID_DEBUG_APPLIANCE=android (70-uaccess.rules).
          services.udev.extraRules = ''
            # Android ADB / Fastboot — group access for seatless sessions (agents, SSH)
            ENV{ID_DEBUG_APPLIANCE}=="android", MODE="0660", GROUP="${adbGroup}"
          '';
        };
    }))

    (lib.mkIf cfg.enable (env.selectPlatform {
      darwin = {
        homebrew = {
          casks = [
            "android-studio"
            "android-platform-tools"
          ];
        };
        home-manager.users.${env.user}.home = {
          sessionVariables = {
            ANDROID_HOME = "${env.home}/Library/Android/sdk";
            CAPACITOR_ANDROID_STUDIO_PATH = "/Applications/Android Studio.app/Contents/MacOS/studio";
          };
        };
      };
      linux =
        let
          majorVersion = cfg.android-version;
          systemImagePkg = "system-images-android-${majorVersion}-google-apis-playstore-x86-64";
          systemImageStr = "system-images;android-${majorVersion};google_apis_playstore;x86_64";
          finalSdkPkgs = android-nixpkgs.sdk.${system}
            (sdkPkgs: with sdkPkgs;
            [
              # Run `nix flake show github:tadfisher/android-nixpkgs` to see all available sdk packages
              sdkPkgs."build-tools-${majorVersion}-0-0"
              sdkPkgs."platforms-android-${majorVersion}"
              sdkPkgs."sources-android-${majorVersion}"
              sdkPkgs.${systemImagePkg}
              cmdline-tools-latest
              platform-tools
              emulator
              ndk-29-0-14206865
              cmake-4-1-2
            ]);
          sdkPath = ".android";
        in
        {
          nixpkgs.config.android_sdk.accept_license = true;
          environment.systemPackages = with pkgs; [
            scrcpy # For mirroring the screen of your phone to your computer
            finalSdkPkgs
            (writeShellScriptBin "android-emulator-start" ''
              set -euo pipefail

              if [[ $# -lt 1 ]]; then
                echo "usage: android-emulator-start <avd-name> [extra-emulator-args...]" >&2
                exit 1
              fi

              avd_name="$1"
              shift

              # Prefer host acceleration when an NVIDIA GPU is available.
              gpu_mode="auto"
              if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1; then
                gpu_mode="host"

                # Remote shells (for example SSH) have no display or Vulkan set.
                # Point the emulator at the active display and the NVIDIA Vulkan driver.
                if [[ -z "''${XDG_RUNTIME_DIR:-}" && -d "/run/user/$(id -u)" ]]; then
                  export XDG_RUNTIME_DIR="/run/user/$(id -u)"
                fi
                if [[ -z "''${DISPLAY:-}" && -S /tmp/.X11-unix/X0 ]]; then
                  export DISPLAY=:0
                fi
                if [[ -n "''${XDG_RUNTIME_DIR:-}" && -z "''${WAYLAND_DISPLAY:-}" ]]; then
                  for sock in "''${XDG_RUNTIME_DIR}"/wayland-*; do
                    if [[ -S "$sock" ]]; then
                      export WAYLAND_DISPLAY="$(basename "$sock")"
                      break
                    fi
                  done
                fi
                if [[ -z "''${VK_ICD_FILENAMES:-}" && -f /run/opengl-driver/share/vulkan/icd.d/nvidia_icd.json ]]; then
                  export VK_ICD_FILENAMES=/run/opengl-driver/share/vulkan/icd.d/nvidia_icd.json
                fi

                # The emulator dlopens libGL.so.1 (GLX), which is on no default
                # library path on NixOS. Without it, renderer init fails with
                # "Could not query GLX version" / "Could not start renderer (-2)"
                # and leaves an orphan qemu process behind (no adb registration).
                export LD_LIBRARY_PATH="${pkgs.libglvnd}/lib:/run/opengl-driver/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
              fi

              ${finalSdkPkgs}/bin/emulator -avd "$avd_name" -gpu "$gpu_mode" "$@"
            '')
            (writeShellScriptBin "android-emulator-create" ''
              set -euo pipefail

              if [[ $# -lt 2 ]]; then
                echo "usage: android-emulator-create <avd-name> <device-id>" >&2
                exit 1
              fi

              avd_name="$1"
              device_id="$2"

              ${finalSdkPkgs}/bin/avdmanager create avd --name "$avd_name" --package "${systemImageStr}" --device "$device_id" --sdcard "2048M" --force
            '')
          ];
          home-manager.users.${env.user} = {
            home = {
              sessionVariables = {
                ANDROID_HOME = "${env.home}/${sdkPath}/sdk";
                ANDROID_SDK_ROOT = "${env.home}/${sdkPath}/sdk";
                ANDROID_AVD_ROOT = "${env.home}/${sdkPath}/avd";
                CAPACITOR_ANDROID_STUDIO_PATH = "${lib.getExe pkgs.android-studio}";
              };
              file."${sdkPath}/sdk".source = "${finalSdkPkgs}/share/android-sdk";
            };
          };
          users.users.${env.user}.extraGroups = [ "kvm" ];
        };
    }))
  ];
}
