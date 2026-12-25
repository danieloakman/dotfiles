# T3 Code — minimal web GUI for coding agents.
# https://t3.codes
#
# Tailnet access is the desktop server's own port on each machine
# (http://<magicdns>:3773), not a Tailscale Service name. A shared svc: name
# can only point at one host, and the phone should add each computer itself.
# Headless hosts run `serve` on the same port instead of the desktop app.
{ env, inputs, config, lib, pkgs, ... }:
let
  cfg = config.my.programs.t3code;
  inherit (cfg) serve;
  # Desktop scans upward from this port. The firewall hole matches the first
  # choice; a busy 3773 makes the app move and this rule miss it.
  tailnetPort = 3773;
  desktopSettings = "${env.home}/.t3/userdata/desktop-settings.json";
  # The weekly nixpkgs pin lags upstream (0.1.8), so take t3code from the
  # `nixpkgs-unstable` tack pin (bump: `tack update nixpkgs-unstable`).
  # TODO: use pkgs.t3code once the weekly pin ships 0.1.17 or newer.
  t3code = inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}.t3code;
  # lib.hm exists only inside the Home Manager module, not NixOS lib.
  networkAccessActivation = ''
    settings=${lib.escapeShellArg desktopSettings}
    $DRY_RUN_CMD mkdir -p "$(dirname "$settings")"
    if [ ! -f "$settings" ] || [ ! -s "$settings" ]; then
      current='{}'
    else
      current=$(cat "$settings")
    fi
    updated=$(printf '%s\n' "$current" | ${lib.getExe pkgs.jq} '.serverExposureMode = "network-accessible"')
    tmp=$(mktemp)
    printf '%s\n' "$updated" > "$tmp"
    $DRY_RUN_CMD mv "$tmp" "$settings"
  '';
in
{
  options.my.programs.t3code = {
    enable = lib.mkEnableOption ''
      T3 Code (t3code): install via Home Manager's programs.t3code
    '';

    serve.enable = lib.mkEnableOption ''
      headless `t3 serve` as a Linux systemd user service on TCP
      ${toString tailnetPort} (loopback only without `tailnet.enable`).
      Pair with `t3 pair`. Activation then stops setting the desktop app to
      network-accessible, since both would share ~/.t3 and the port; it does
      not reset a value set earlier.
    '';

    tailnet.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Bind the desktop server on all interfaces and open TCP ${toString tailnetPort}
        on tailscale0 only. Every other interface but loopback is dropped,
        including trusted ones.
        Reach a machine at http://<its MagicDNS name>:${toString tailnetPort}
        while the T3 Code app is running. Restart the app after this changes;
        it reads ~/.t3/userdata/desktop-settings.json on startup.
      '';
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      home-manager.users.${env.user} = { lib, ... }: {
        programs.t3code = {
          enable = true;
          package = t3code;
        };

        home.activation = lib.mkIf (cfg.tailnet.enable && !serve.enable) {
          t3codeNetworkAccess = lib.hm.dag.entryAfter [ "writeBoundary" ] networkAccessActivation;
        };
      };
    }
    {
      assertions = [
        {
          assertion = !serve.enable || env.platform == "linux";
          message = "my.programs.t3code.serve.enable is only supported on Linux.";
        }
      ];
    }
    (lib.mkIf serve.enable (env.selectPlatform {
      linux = {
        # Keep the user service up without an interactive login.
        users.users.${env.user}.linger = true;

        home-manager.users.${env.user}.systemd.user.services.t3code-serve = {
          Unit = {
            Description = "T3 Code headless server";
            After = [ "network-online.target" ];
            Wants = [ "network-online.target" ];
            StartLimitIntervalSec = 0;
          };
          Service = {
            WorkingDirectory = "%h";
            # Prints a one-time pairing token (5 min TTL) to the user journal.
            ExecStart = lib.escapeShellArgs [
              (lib.getExe' t3code "t3")
              "serve"
              "--host"
              (if cfg.tailnet.enable then "0.0.0.0" else "127.0.0.1")
              "--port"
              (toString tailnetPort)
            ];
            Restart = "always";
            RestartSec = "30s";
          };
          Install.WantedBy = [ "default.target" ];
        };

        # Same OOM preference as orca-serve. t3 moves agents into its own scopes
        # and sets their score to 300 itself.
        my.services.appctl.services.t3code = {
          description = "T3 Code headless server";
          units = [ "t3code-serve.service" ];
          scope = "user";
          inherit (env) user;
          oomScoreAdjust = config.my.services.appctl.agentRuntimeOomScoreAdjust;
        };
      };
    }))
    (lib.mkIf cfg.tailnet.enable (env.selectPlatform {
      linux = {
        # Explicit on tailscale0 so this survives a change to trustedInterfaces.
        networking.firewall.interfaces."tailscale0".allowedTCPPorts = [ tailnetPort ];
        # trustedInterfaces (e.g. ve-qbittorrent) skip the port lists, so drop
        # ahead of them. Inserted at the top: the lo accept ends up first.
        networking.firewall.extraCommands = ''
          ip46tables -I nixos-fw 1 ! -i tailscale0 -p tcp --dport ${toString tailnetPort} -j DROP
          ip46tables -I nixos-fw 1 -i lo -p tcp --dport ${toString tailnetPort} -j nixos-fw-accept
        '';
      };
    }))
  ]);
}
