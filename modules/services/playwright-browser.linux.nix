# Headed real Chrome on a virtual display with a persistent profile, for playwright-cli.
# Xvfb :99 -> Chrome (CDP on localhost) + x11vnc -> websockify/noVNC, published only
# as a tailnet-only Tailscale service (never Funnel). Bots attach over CDP, so logins
# persist across runs and reboots; Daniel can watch/step in (captcha, 2FA) via noVNC.
#
# Admin steps (outside this repo):
# - Tailscale ACL/grant: restrict `svc:<tailscale-service>` to Dan's devices only
#   (the noVNC session is a logged-in browser and has no VNC password).
{ config, lib, pkgs, env, ... }:
let
  cfg = config.my.services.playwright-browser;
  inherit (cfg) display;
  profileDir = "${env.home}/.local/state/playwright/${cfg.profile}";
  cdpEndpoint = "http://127.0.0.1:${toString cfg.cdp-port}";
  novncRoot = "${pkgs.novnc}/share/webapps/novnc";
  browserUrl = "https://${cfg.tailscale-service}.${cfg.tailnet-domain}/vnc.html?autoconnect=true&resize=scale&reconnect=true&reconnect_delay=2000&show_dot=true";
  loginScript = pkgs.writeShellApplication {
    name = "playwright-browser-login";
    text = ''
      systemctl --user start playwright-xvfb playwright-chrome playwright-x11vnc playwright-novnc
      echo "Open: ${browserUrl}"
      ${lib.optionalString (!cfg.default-browser) "xdg-open ${lib.escapeShellArg browserUrl} 2>/dev/null || true"}
    '';
  };
  # xdg-open / BROWSER compatible: opens each URL as a new tab in the CDP Chrome.
  openScript = pkgs.writeShellApplication {
    name = "playwright-browser-open";
    runtimeInputs = [ pkgs.curl pkgs.jq ];
    text = ''
      endpoint=${lib.escapeShellArg cdpEndpoint}
      if [ "$#" -eq 0 ]; then
        echo "usage: playwright-browser-open <url>..." >&2
        exit 2
      fi
      for url in "$@"; do
        # Chrome 111+ requires PUT for /json/new.
        if ! curl -fsS -o /dev/null -X PUT "$endpoint/json/new?$(jq -rn --arg u "$url" '$u|@uri')"; then
          echo "playwright-browser-open: cannot reach Chrome CDP at $endpoint (is playwright-chrome running?)" >&2
          echo "  systemctl --user status playwright-chrome playwright-xvfb" >&2
          exit 1
        fi
      done
    '';
  };
  # Chrome's window frame and toolbar sit outside --window-size; with no window manager,
  # a window-sized screen clips the right-edge profile button. Pad the screen.
  screenResolution = "${toString (cfg.width + 80)}x${toString (cfg.height + 60)}";
in
{
  options.my.services.playwright-browser = {
    enable = lib.mkEnableOption "Headed Chrome on Xvfb with a persistent profile, viewable via noVNC over Tailscale";
    profile = lib.mkOption {
      type = lib.types.str;
      default = "default";
      description = "Profile name; stored under ~/.local/state/playwright/<profile> (mode 0700).";
    };
    display = lib.mkOption {
      type = lib.types.str;
      default = ":99";
      description = "X display for the virtual screen.";
    };
    width = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1440;
      description = "Chrome window width (px); the Xvfb screen is 80px wider.";
    };
    height = lib.mkOption {
      type = lib.types.ints.positive;
      default = 900;
      description = "Chrome window height (px); the Xvfb screen is 60px taller.";
    };
    cdp-port = lib.mkOption {
      type = lib.types.port;
      default = 9222;
      description = "Chrome remote-debugging port (127.0.0.1 only); playwright-cli attaches here.";
    };
    vnc-port = lib.mkOption { type = lib.types.port; default = 5999; description = "x11vnc port (127.0.0.1 only)."; };
    novnc-port = lib.mkOption { type = lib.types.port; default = 6080; description = "noVNC/websockify port (127.0.0.1 only)."; };
    tailnet-domain = lib.mkOption {
      type = lib.types.str;
      default = "dinosaur-crocodile.ts.net";
      description = "MagicDNS suffix of the tailnet.";
    };
    default-browser = lib.mkEnableOption "making this Chrome the default browser (xdg-open, BROWSER, http/https/html handlers) via its CDP endpoint";
    tailscale-service = lib.mkOption {
      type = lib.types.str;
      default = "browser";
      description = "Tailscale service name (https://<name>.<tailnet>.ts.net).";
    };
  };

  config = lib.mkIf cfg.enable {
    # Keep the user services running from boot without an interactive login.
    users.users.${env.user}.linger = true;

    # playwright-cli attaches to the long-lived headed Chrome (persistent profile),
    # wrapper-level so shells, systemd and Telegram/Orca agents all get it.
    my.programs.playwright-cli.cdpEndpoint = lib.mkIf config.my.programs.playwright-cli.enable cdpEndpoint;

    environment.sessionVariables.BROWSER = lib.mkIf cfg.default-browser (lib.getExe openScript);

    # Tailnet-only HTTPS in front of localhost noVNC. Never Funnel.
    services.tailscale.serve.services.${cfg.tailscale-service} = {
      endpoints."tcp:443" = "http://127.0.0.1:${toString cfg.novnc-port}";
    };

    my.services.homepage.services."Remote browser view" = {
      description = "Agent browser (noVNC)";
      href = browserUrl;
      group = "AI";
      icon = "mdi-monitor";
    };

    home-manager.users.${env.user} = { lib, ... }: {
      home.packages = [ loginScript ] ++ lib.optional cfg.default-browser openScript;

      xdg.desktopEntries.playwright-browser-open = lib.mkIf cfg.default-browser {
        name = "Playwright Chrome (noVNC)";
        exec = "${lib.getExe openScript} %U";
        noDisplay = true;
        mimeType = [ "text/html" "x-scheme-handler/http" "x-scheme-handler/https" ];
      };
      xdg.mimeApps = lib.mkIf cfg.default-browser {
        enable = true;
        defaultApplications = lib.genAttrs
          [ "text/html" "x-scheme-handler/http" "x-scheme-handler/https" ]
          (_: "playwright-browser-open.desktop");
      };

      # Profile holds session cookies: 0700, under ~/.local/state (not in Syncthing's ~/sync).
      home.activation.playwrightBrowserProfile = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        $DRY_RUN_CMD mkdir -p ${lib.escapeShellArg profileDir}
        $DRY_RUN_CMD chmod 0700 ${lib.escapeShellArg profileDir} ${lib.escapeShellArg (builtins.dirOf profileDir)}
      '';

      systemd.user.services = {
        playwright-xvfb = {
          Unit.Description = "Xvfb virtual display ${display} for playwright Chrome";
          Service = {
            ExecStart = "${pkgs.xvfb}/bin/Xvfb ${display} -screen 0 ${screenResolution}x24 -nolisten tcp";
            Restart = "on-failure";
            RestartSec = 3;
          };
          Install.WantedBy = [ "default.target" ];
        };

        # Dependents use Wants+After, not Requires/PartOf: a stop of Xvfb (e.g. from a
        # switch) would be propagated as a plain stop and never restart them. With Wants they
        # lose the X connection, exit, and Restart=always revives them (pulling Xvfb back up).
        playwright-chrome = {
          Unit = {
            Description = "Headed Google Chrome (persistent profile, CDP on localhost)";
            Wants = [ "playwright-xvfb.service" ];
            After = [ "playwright-xvfb.service" ];
          };
          Service = {
            Environment = [ "DISPLAY=${display}" ];
            # CDP is unauthenticated: any local user can drive this browser (127.0.0.1 only).
            ExecStart = lib.concatStringsSep " " [
              (lib.getExe pkgs.google-chrome)
              "--user-data-dir=${profileDir}"
              "--remote-debugging-address=127.0.0.1"
              "--remote-debugging-port=${toString cfg.cdp-port}"
              "--window-position=0,0"
              "--window-size=${toString cfg.width},${toString cfg.height}"
              "--no-first-run"
              "--no-default-browser-check"
              # Cookies are encrypted with Chrome's fixed "basic" key, i.e. weak at rest.
              # libsecret/gnome-keyring needs an unlocked login keyring, which a headless
              # boot-time session lacks; the profile's 0700 perms are the real protection.
              "--password-store=basic"
            ];
            Restart = "always";
            RestartSec = 5;
          };
          Install.WantedBy = [ "default.target" ];
        };

        playwright-x11vnc = {
          Unit = {
            Description = "x11vnc on ${display} (localhost only)";
            Wants = [ "playwright-xvfb.service" ];
            After = [ "playwright-xvfb.service" ];
          };
          Service = {
            ExecStart = lib.concatStringsSep " " [
              "${pkgs.x11vnc}/bin/x11vnc"
              "-display ${display}"
              "-localhost -rfbport ${toString cfg.vnc-port}"
              # No VNC auth by decision: gated by Tailscale only (127.0.0.1 bind + tailscale serve, no Funnel).
              "-nopw -forever -shared -noxdamage -quiet"
            ];
            Restart = "always";
            RestartSec = 3;
          };
          Install.WantedBy = [ "default.target" ];
        };

        playwright-novnc = {
          Unit = {
            Description = "noVNC web UI (localhost only; published via Tailscale service)";
            Wants = [ "playwright-x11vnc.service" ];
            After = [ "playwright-x11vnc.service" ];
          };
          Service = {
            ExecStart = "${lib.getExe pkgs.python3Packages.websockify} --web ${novncRoot} 127.0.0.1:${toString cfg.novnc-port} 127.0.0.1:${toString cfg.vnc-port}";
            Restart = "always";
            RestartSec = 3;
          };
          Install.WantedBy = [ "default.target" ];
        };
      };
    };

    my.programs.agents.rules.playwright-browser = lib.mkIf config.my.programs.agents.enable ''
      ## Browser logins (playwright-cli)
      - `PLAYWRIGHT_MCP_CDP_ENDPOINT` points playwright-cli at a long-lived headed Chrome on a virtual display (persistent profile, stays logged in across runs and reboots). Use `playwright-cli` as normal; do not launch your own browser, pass `--isolated`, or delete the profile.
      - Do not log in to a site with credentials you were not given. If a login, captcha or 2FA step needs a human, stop and invoke `/ask-via-telegram` with the noVNC URL ${browserUrl} , the site and the step. Wait for the answer, then continue (Chrome keeps the page open; re-snapshot after Dan answers `done`). On timeout or `cancel`, stop and report. Orca bots: use your own bot skill of that name (the skill is not model-invocable).
      - If the CDP endpoint is unreachable: `systemctl --user status playwright-chrome playwright-xvfb`.
    '';
  };
}
