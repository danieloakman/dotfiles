# Read-only JSON status feed of Orca bots for a phone Home screen widget.
# A user timer rewrites the file; `tailscale serve` publishes it on the host's
# existing tailnet-only :443 as /orca-status.json (never Funnel).
{ config, lib, pkgs, env, ... }:
let
  cfg = config.my.services.orca-status-feed;
  ts = lib.getExe config.services.tailscale.package;
  feed = lib.getExe' config.my.programs.bun-scripts.package "orca-status-feed";
  orcaBin = lib.getExe' config.my.programs.orca.package "orca";
  userData = "${env.home}/.config/orca";
  outFile = "${env.home}/.local/state/orca-status-feed/orca-status.json";
in
{
  options.my.services.orca-status-feed = {
    enable = lib.mkEnableOption ''
      publishing a JSON status feed of Orca bots at
      https://<host>.<tailnet>.ts.net/orca-status.json (tailnet only)
    '';

    interval = lib.mkOption {
      type = lib.types.str;
      default = "60s";
      description = "How often the feed file is regenerated (systemd time span).";
    };

    path = lib.mkOption {
      type = lib.types.str;
      default = "/orca-status.json";
      description = "URL path on the host's tailscale serve :443 handler.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.my.programs.bun-scripts.enable && config.my.programs.orca.enable;
        message = "my.services.orca-status-feed requires my.programs.bun-scripts.enable and my.programs.orca.enable.";
      }
    ];

    users.users.${env.user}.linger = true;

    home-manager.users.${env.user} = {
      systemd.user.services.orca-status-feed = {
        Unit.Description = "Write Orca bot status feed";
        Service = {
          Type = "oneshot";
          Environment = [ "ORCA_USER_DATA_PATH=${userData}" ];
          # Failure leaves the last good file in place (atomic rename on success only).
          ExecStart = "${feed} --out ${outFile} --orca ${orcaBin}";
        };
      };

      systemd.user.timers.orca-status-feed = {
        Unit.Description = "Refresh Orca bot status feed";
        Timer = {
          OnBootSec = "30s";
          OnUnitActiveSec = cfg.interval;
        };
        Install.WantedBy = [ "timers.target" ];
      };
    };

    # Adds a path handler to the host's root :443 serve config. Does not touch
    # other handlers (/cockpit) or svc: services. Idempotent: re-running with
    # the same path/target is a no-op.
    systemd.services.orca-status-feed-serve = {
      description = "Publish Orca status feed via tailscale serve (tailnet only)";
      after = [ "tailscaled.service" "tailscale-serve.service" ];
      wants = [ "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      restartTriggers = [ cfg.path ];
      # Retry until tailscaled is up instead of staying failed until reboot.
      unitConfig.StartLimitIntervalSec = 0;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = "15s";
      };
      script = ''
        # tailscaled may not be connected yet at boot; wait up to 2 minutes.
        for _ in $(seq 60); do
          ${ts} status --json 2>/dev/null | ${lib.getExe pkgs.gnugrep} -q '"BackendState": "Running"' && break
          sleep 2
        done
        # Fail loudly (systemd retries) rather than serving nothing silently.
        ${ts} status --json 2>/dev/null | ${lib.getExe pkgs.gnugrep} -q '"BackendState": "Running"'
        # Seed a placeholder so the served path exists before the first timer run.
        ${pkgs.coreutils}/bin/install -d -o ${env.user} -m 755 ${lib.escapeShellArg (builtins.dirOf outFile)}
        if [ ! -e ${lib.escapeShellArg outFile} ]; then
          printf '{"updated":"%s","bots":[]}\n' "$(${pkgs.coreutils}/bin/date -u +%Y-%m-%dT%H:%M:%S.000Z)" > ${lib.escapeShellArg outFile}
          ${pkgs.coreutils}/bin/chown ${env.user} ${lib.escapeShellArg outFile}
          ${pkgs.coreutils}/bin/chmod 644 ${lib.escapeShellArg outFile}
        fi
        ${ts} serve --bg --https=443 --set-path=${lib.escapeShellArg cfg.path} ${lib.escapeShellArg outFile}
      '';
    };
  };
}
