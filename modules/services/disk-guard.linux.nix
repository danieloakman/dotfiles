# Mara disk guards: prune regenerable dev caches, and alert when / is nearly full.
# Enabled per host (`my.services.disk-guard.enable`). Does not touch the Nix
# store — that stays with programs.nh.clean and nix.settings min-free/max-free.
{ config, lib, pkgs, env, ... }:
let
  cfg = config.my.services.disk-guard;

  # msg-grokbot is home.packages from my.programs.grok-bot.msgCli. With
  # useUserPackages off, that profile is ~/.nix-profile.
  msgBin = "${config.home-manager.users.${env.user}.home.profileDirectory}/bin/msg-grokbot";

  pruneDevCaches = pkgs.writeShellApplication {
    name = "prune-dev-caches";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.uv
      pkgs.pnpm
      pkgs.nodejs_26
    ];
    text = ''
      : "''${HOME:?HOME is required}"

      # Partial prune only. Nothing here deletes a cache root.
      # ~/.cache/go-build is skipped: the go command trims that itself.
      # ~/.config, repos, and service data are not in the allowlist.

      run() {
        echo "==> $*"
        if "$@"; then
          return 0
        fi
        echo "warning: $* failed" >&2
        return 0
      }

      # Unused entries only. Not `uv cache clean` (that wipes the cache).
      run uv cache prune
      # Unreferenced packages only. --yes skips the confirm prompt (no TTY).
      run pnpm store prune --yes
      # Garbage-collects unneeded cache data and checks integrity. Not a wipe.
      run npm cache verify

      # relatime (ext4 default) updates atime at most once a day, and only
      # when the previous atime is older than mtime or about a day stale.
      # -atime +N therefore means "not read or written for about N days",
      # with roughly a day of slack. Recently used artifacts stay.
      prune_unaccessed() {
        local dir="$1"
        case "$dir" in
          "$HOME"/.gradle/caches|"$HOME"/.bun/install/cache) ;;
          *)
            echo "refusing to touch $dir" >&2
            return 1
            ;;
        esac
        if [[ -L "$dir" ]]; then
          echo "skip symlink $dir" >&2
          return 0
        fi
        if [[ ! -d "$dir" ]]; then
          echo "skip missing $dir"
          return 0
        fi
        local n
        n="$(find "$dir" -xdev -type f -atime +${toString cfg.cacheFileAgeDays} -printf x | wc -c | tr -d '[:space:]')"
        find "$dir" -xdev -type f -atime +${toString cfg.cacheFileAgeDays} -delete \
          || echo "warning: prune $dir had errors" >&2
        echo "removed $n files not accessed in ${toString cfg.cacheFileAgeDays}+ days under $dir"
      }

      prune_unaccessed "$HOME/.gradle/caches"
      prune_unaccessed "$HOME/.bun/install/cache"

      # This user's scratch files under /tmp, unmodified for N days.
      # Symlinks are skipped so a link cannot aim rm at a repo.
      # Directories are removed only once they are empty.
      if [[ -d /tmp ]]; then
        find /tmp -xdev -mindepth 1 -user "$(id -un)" -mtime +${toString cfg.tmpAgeDays} -type f -delete \
          || echo "warning: /tmp file prune had errors" >&2
        find /tmp -xdev -mindepth 1 -user "$(id -un)" -mtime +${toString cfg.tmpAgeDays} -type d -empty -delete \
          || echo "warning: /tmp directory prune had errors" >&2
      fi
    '';
  };

  diskAlert = pkgs.writeShellApplication {
    name = "mara-disk-alert";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
    ];
    text = ''
      threshold=${toString cfg.usageThresholdPercent}
      debounce=${toString cfg.alertDebounceSec}
      msgbin=${lib.escapeShellArg msgBin}
      stamp="''${STATE_DIRECTORY:?}/last-alert"

      use="$(df -P / | awk 'NR==2 { gsub(/%/, "", $5); print $5 }')"
      if [[ ! "$use" =~ ^[0-9]+$ ]]; then
        echo "could not parse disk usage from df" >&2
        exit 1
      fi

      if [ "$use" -lt "$threshold" ]; then
        exit 0
      fi

      now="$(date +%s)"
      if [ -f "$stamp" ]; then
        last="$(tr -d '[:space:]' <"$stamp")"
        if [[ "$last" =~ ^[0-9]+$ ]] && [ $((now - last)) -lt "$debounce" ]; then
          echo "/ is ''${use}% (threshold ''${threshold}); last alert is within ''${debounce}s"
          exit 0
        fi
      fi

      human="$(df -hP / | awk 'NR==2 { printf "%s used of %s, %s free", $3, $2, $4 }')"
      if ! "$msgbin" --to darrow --from mara --subject "Mara disk" "/ is ''${use}% full (''${human})."; then
        echo "msg-grokbot failed" >&2
        exit 1
      fi
      printf '%s\n' "$now" >"$stamp"
    '';
  };
in
{
  options.my.services.disk-guard = {
    enable = lib.mkEnableOption ''
      Weekly user timer that prunes regenerable dev caches, and an hourly
      timer that messages Darrow (for Daniel) when / is at or above usageThresholdPercent.
    '';

    usageThresholdPercent = lib.mkOption {
      type = lib.types.ints.between 1 99;
      default = 85;
      description = "Alert when `df` reports / at or above this percent used.";
    };

    alertDebounceSec = lib.mkOption {
      type = lib.types.ints.positive;
      default = 24 * 60 * 60;
      description = "Minimum seconds between disk alerts while / stays over the threshold.";
    };

    cacheFileAgeDays = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = ''
        Delete files under ~/.gradle/caches and ~/.bun/install/cache that
        have not been accessed for this many days (`find -atime`).
      '';
    };

    tmpAgeDays = lib.mkOption {
      type = lib.types.ints.positive;
      default = 7;
      description = "Delete this user's /tmp files not modified for this many days.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.my.programs.grok-bot.msgCli.enable;
        message = "my.services.disk-guard.enable requires my.programs.grok-bot.msgCli.enable (msg-grokbot).";
      }
    ];

    # User timers need the user manager up without a login.
    users.users.${env.user}.linger = true;

    home-manager.users.${env.user} = {
      systemd.user.services.prune-dev-caches = {
        Unit.Description = "Prune unused or old regenerable dev caches";
        Service = {
          Type = "oneshot";
          ExecStart = lib.getExe pruneDevCaches;
        };
      };

      systemd.user.timers.prune-dev-caches = {
        Unit.Description = "Weekly prune of regenerable dev caches";
        Timer = {
          # nh-clean uses OnCalendar=weekly (Monday 00:00). Run later in the week.
          OnCalendar = "Wed *-*-* 04:00:00";
          Persistent = true;
          RandomizedDelaySec = "30min";
        };
        Install.WantedBy = [ "timers.target" ];
      };

      systemd.user.services.mara-disk-alert = {
        Unit = {
          Description = "Alert when / is at or above ${toString cfg.usageThresholdPercent}%";
          After = [ "network-online.target" ];
          Wants = [ "network-online.target" ];
        };
        Service = {
          Type = "oneshot";
          StateDirectory = "mara-disk-alert";
          ExecStart = lib.getExe diskAlert;
        };
      };

      systemd.user.timers.mara-disk-alert = {
        Unit.Description = "Hourly check of / usage";
        Timer = {
          OnCalendar = "hourly";
          Persistent = true;
        };
        Install.WantedBy = [ "timers.target" ];
      };
    };
  };
}
