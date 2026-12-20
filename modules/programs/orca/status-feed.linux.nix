# Read-only JSON status feed of Orca bots for a phone Home screen widget.
# A user timer rewrites the file; `tailscale serve` publishes it on the host's
# existing tailnet-only :443 as /orca-status.json (never Funnel).
# With `base-url` set, each bot also gets a static bounce page at
# <base-url>/open/<id>/ that redirects to orca://bot/<id>: phone widgets can only
# open https links, so the feed's `link` points at the page instead of the deep link.
{ config, lib, pkgs, env, ... }:
let
  cfg = config.my.programs.orca.status-feed;
  ts = lib.getExe config.services.tailscale.package;
  feed = lib.getExe' config.my.programs.bun-scripts.package "orca-status-feed";
  orcaBin = lib.getExe' config.my.programs.orca.package "orca";
  userData = "${env.home}/.config/orca";
  outFile = "${env.home}/.local/state/orca-status-feed/orca-status.json";
  openDir = "${env.home}/.local/state/orca-status-feed/open";
  withOpen = cfg.base-url != null;
  openArgs = lib.optionalString withOpen
    "--link-base ${lib.escapeShellArg "${cfg.base-url}${cfg.open-path}"} --open-dir ${lib.escapeShellArg openDir}";
in
{
  options.my.programs.orca.status-feed = {
    enable = lib.mkEnableOption ''
      publishing a JSON status feed of Orca bots at
      https://<host>.<tailnet>.ts.net/orca-status.json (tailnet only)
    '';

    interval = lib.mkOption {
      type = lib.types.str;
      default = "5min";
      description = "How often the feed file is regenerated (systemd time span).";
    };

    path = lib.mkOption {
      type = lib.types.str;
      default = "/orca-status.json";
      description = "URL path on the host's tailscale serve :443 handler.";
    };

    base-url = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "https://mara.dinosaur-crocodile.ts.net";
      description = ''
        https origin that tailscale serve publishes on (tailnet only). When set,
        the feed links each bot to a bounce page under `open-path` that opens the
        Orca app, instead of the orca:// deep link (which a widget cannot open).
      '';
    };

    open-path = lib.mkOption {
      type = lib.types.str;
      default = "/open";
      description = "URL path of the bounce pages on the tailscale serve :443 handler (used with base-url).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.my.programs.bun-scripts.enable;
        message = "my.programs.orca.status-feed requires my.programs.bun-scripts.enable.";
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
          ExecStart = "${feed} --out ${outFile} --orca ${orcaBin} ${openArgs}";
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
      restartTriggers = [ cfg.path cfg.open-path (toString withOpen) ];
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
      '' + lib.optionalString withOpen ''
        # Bounce pages (one static dir per bot id, written by the feed timer).
        ${pkgs.coreutils}/bin/install -d -o ${env.user} -m 755 ${lib.escapeShellArg openDir}
        ${ts} serve --bg --https=443 --set-path=${lib.escapeShellArg cfg.open-path} ${lib.escapeShellArg openDir}
      '';
    };
  };
}
