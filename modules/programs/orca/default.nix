# Orca — agent development environment (ADE).
# https://orca.dev/
# Linux desktop: extracted AppImage + autoPatchelf as `orca-ide` (no bwrap/FHS).
# Darwin: Homebrew cask stablyai/orca/orca.
# Headless runtime: my.programs.orca.serve → orca-server tarball.
{ env
, config
, lib
, pkgs
, ...
}:
let
  cfg = config.my.programs.orca;
  inherit (cfg) serve;

  # Keep in sync with `_package.nix` / `_server.nix` defaults and skills source rev.
  version = "1.4.323";

  orcaSkillNames = [
    "orca-cli"
    "orchestration"
    "orca-computer-use"
    "orca-linear"
    "orca-jira"
    "orca-emulator"
    "orca-emulator-android"
    "orca-per-workspace-env"
    "orca-plugin-authoring"
  ];

  defaultPackage = pkgs.callPackage ./_package.nix { inherit version; };
  defaultServerPackage = pkgs.callPackage ./_server.nix { inherit version; };

  # Computer Use (`orca computer`) shells out to PATH `python3` and needs
  # PyGObject + Atspi typelibs on that same interpreter. Bare `python3` from
  # elsewhere on the system profile cannot `import gi`. Wrap a withPackages
  # env so GI_TYPELIB_PATH is set even outside nix-shell (setup hooks do not
  # run for environment.systemPackages).
  orcaComputerUsePython =
    let
      pythonEnv = pkgs.python3.withPackages (ps: [ ps.pygobject3 ]);
      giLibs = with pkgs; [
        at-spi2-core
        glib
        gobject-introspection
      ];
      giPath = lib.makeSearchPathOutput "lib" "lib/girepository-1.0" giLibs;
    in
    pkgs.runCommand "python3-orca-computer-use"
      {
        nativeBuildInputs = [ pkgs.makeWrapper ];
      }
      ''
        mkdir -p $out/bin
        makeWrapper ${pythonEnv}/bin/python3 $out/bin/python3 \
          --prefix GI_TYPELIB_PATH : ${lib.escapeShellArg giPath}
        ln -sf python3 $out/bin/python
      '';

  # Sparse checkout of skills/ only (full repo is hundreds of MB).
  # Bump with version:
  #   nix-build -E 'with import <nixpkgs> {}; fetchFromGitHub {
  #     owner="stablyai"; repo="orca"; rev="vVERSION";
  #     sparseCheckout=["skills"]; hash=""; }'  # read "got:"
  orcaSkillsSrc = pkgs.fetchFromGitHub {
    owner = "stablyai";
    repo = "orca";
    rev = "v${version}";
    sparseCheckout = [ "skills" ];
    hash = "sha256-KU00FNWWytHTAeBluJdEFCjVBdBsQLhQK2beW57JRpc=";
  };

  # Always-on skill descriptions cost tokens every turn. Keep fetching upstream
  # skill dirs (bodies stay version-matched on orcaSkillsSrc bumps) and only
  # rewrite the YAML `description` for the three default/discovery skills.
  orcaSkillShortDescriptions = {
    orca-cli = "Operate Orca via the `orca` CLI ($orca-cli): Orca worktree, terminals, repos, automations, Orca browser, handoff/handover, ask another agent (paired servers). Prefer over raw git worktree or Computer Use when Orca state is involved. Not for plain HTTP/API.";
    orchestration = "Use for /orchestration, fan-out/reviews, \"Have Codex/Claude review\", other-agent worktrees, or when you are a dispatched worker (Task/Dispatch IDs). One-way handoff → orca-cli. Local subagents stay local unless Orca workers or a named agent is asked.";
    orca-computer-use = "Drive a local app GUI in the background via `orca computer` (accessibility tree, clicks, typing, screenshots) only when shell/CLI/filesystem/HTTP cannot. Not for Orca embedded browser (orca-cli).";
  };

  mkOrcaSkillDir =
    name:
    let
      upstream = "${orcaSkillsSrc}/skills/${name}";
      shortDescription = orcaSkillShortDescriptions.${name} or null;
    in
    if shortDescription == null then
      upstream
    else
      pkgs.runCommand "orca-skill-${name}"
        {
          nativeBuildInputs = [ pkgs.python3 ];
        }
        ''
          mkdir -p $out
          cp -R ${upstream}/. $out/
          chmod -R u+w $out
          python3 ${../set-skill-frontmatter.py} "$out/SKILL.md" ${lib.escapeShellArg shortDescription}
        '';

  # Desktop package autoPatchelfs the AppImage (no bwrap), so agent PTYs keep
  # privileges. Headless serve still uses the plain Node orca-server tarball.
  orcaUserData = "${env.home}/.config/orca";

  # Darwin: Homebrew cask CLI (`orca`). Linux: ELECTRON_RUN_AS_NODE CLI from the package.
  orcaCli = if env.platform == "darwin" then "orca" else lib.getExe' cfg.package "orca";
  jqBin = lib.getExe pkgs.jq;

  serveArgs =
    [
      "serve"
      "--supervise"
      "--no-pairing"
      "--port"
      (toString serve.port)
      "--pairing-address"
      serve.pairing-address
    ]
    ++ lib.optionals (serve.bind != null) [
      "--bind"
      serve.bind
    ]
    ++ lib.optional serve.refuse-public "--refuse-public"
    ++ lib.optional serve.allow-public "--allow-public";

  takeover = "${pkgs.runtimeShell} ${./takeover.sh}";

  # Server mode: `orca-ide` (also the .desktop Exec) stops the server first.
  takeoverPackage = pkgs.symlinkJoin {
    name = "orca-ide-takeover";
    paths = [ cfg.package ];
    postBuild = ''
      rm $out/bin/orca-ide
      ln -s ${pkgs.writeShellScript "orca-ide" ''
        exec ${takeover} launch ${lib.getExe cfg.package} "$@"
      ''} $out/bin/orca-ide
    '';
  };

  # Login + interactive zsh so agents get GH_TOKEN and the profile env.
  desktopServe = pkgs.writeShellScript "orca-desktop-serve" ''
    exec ${lib.getExe pkgs.zsh} -lic ${lib.escapeShellArg "exec ${lib.escapeShellArgs (
      [ (lib.getExe pkgs.xvfb-run) "-a" orcaCli ] ++ serveArgs
    )}"}
  '';
in
{
  options.my.programs.orca = {
    enable = lib.mkEnableOption ''
      Orca (stablyai/orca): agent development environment. Linux installs the
      pinned AppImage extracted + autoPatchelf'd as `orca-ide` (no bubblewrap);
      Darwin installs the Homebrew cask `stablyai/orca/orca` (not Plotly `orca`).
    '';

    package = lib.mkOption {
      type = lib.types.package;
      default = defaultPackage;
      description = "Orca desktop package (Linux AppImage extract). Unused on Darwin (Homebrew).";
    };

    skills = lib.mkOption {
      type = lib.types.listOf (lib.types.enum orcaSkillNames);
      default = [
        "orca-cli"
        "orchestration"
        "orca-computer-use"
      ];
      description = ''
        Orca discovery stubs to install into `my.programs.agents.skill-dirs`.
        Stubs load version-matched guides via the Orca CLI (`skills get`).
        An empty list installs no Orca skills.
      '';
      example = [
        "orca-cli"
        "orchestration"
        "orca-linear"
      ];
    };

    plugins = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "stablyai.orca-nix" ];
      example = [
        "stablyai.orca-nix"
        "stablyai.orca-systemd"
      ];
      description = ''
        Catalog plugin ids (or other `orca plugin install` sources) ensured on
        home-manager activation. Content-only plugins (themes, syntaxes) install
        and enable without approval. Requires an Orca runtime with the plugin
        service (desktop Electron). Headless `orca-serve` (orcad) has no plugin
        service yet — activation warns and continues. Empty list installs nothing.
      '';
    };

    serve = {
      enable = lib.mkEnableOption ''
        Run a headless Orca runtime (`orca-serve serve --supervise --no-pairing`)
        as a Linux systemd user service from the official orca-server tarball
        (plain Node/orcad — no Electron). Pair clients afterward with
        `orca-serve pair --address <pairing-address>` or
        `orca-serve pair --mobile --address <pairing-address>`.
        With `serve.server-mode.enable`, pair with `orca pair` instead.
        Requires `my.programs.orca.enable`. Linux only.
      '';

      package = lib.mkOption {
        type = lib.types.package;
        default = defaultServerPackage;
        description = ''
          Headless Orca server package (official `orca-server-linux-*.tar.gz`).
          Exposed on PATH as `orca-serve`. Do not point this at the AppImage.
        '';
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 6768;
        description = "Port for `orca serve` (`--port`).";
      };

      bind = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = "0.0.0.0";
        example = "100.116.141.37";
        description = ''
          Listen address (`--bind`). Use `0.0.0.0` or the Tailscale IPv4 so
          akatosh / phone on the tailnet can connect. `null` omits `--bind`
          (Orca's default).
        '';
      };

      pairing-address = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "100.116.141.37";
        description = ''
          Address clients should dial (`--pairing-address`): Tailscale IPv4 or
          MagicDNS name (e.g. mara.dinosaur-crocodile.ts.net). Required when
          `serve.enable` is true. Not `127.0.0.1`.
        '';
      };

      refuse-public = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Pass `--refuse-public` (reject non-LAN/Tailscale clients).";
      };

      allow-public = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Pass `--allow-public`. Mutually exclusive with `refuse-public`.";
      };

      server-mode.enable = lib.mkEnableOption ''
        server mode at boot: `orca-serve.service` runs the desktop package's
        `orca serve` under xvfb-run (not orca-server; pair with `orca pair`),
        and `server-mode on` runs once at boot to block sleep. Launching
        desktop Orca stops the server until the app quits. Requires
        `serve.enable` and Hyprland
      '';

      open-firewall = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Allow `serve.port` on the `tailscale0` interface (same pattern as
          headroom). Leave true when clients reach mara over Tailscale.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = !serve.enable || env.platform == "linux";
            message = "my.programs.orca.serve.enable is only supported on Linux.";
          }
          {
            assertion = !serve.enable || serve.pairing-address != "";
            message = "my.programs.orca.serve.enable requires serve.pairing-address.";
          }
          {
            assertion = !(serve.refuse-public && serve.allow-public);
            message = "my.programs.orca.serve: refuse-public and allow-public are mutually exclusive.";
          }
          {
            assertion = !serve.server-mode.enable
              || (serve.enable && env.platform == "linux" && config.my.desktop.hyprland.enable);
            message = "my.programs.orca.serve.server-mode.enable requires serve.enable and Hyprland.";
          }
        ];
      }

      (env.selectPlatform {
        linux = {
          home-manager.users.${env.user}.home.packages = [
            (if serve.server-mode.enable then takeoverPackage else cfg.package)
          ];

          # Expose gi+Atspi on /run/current-system/sw/bin/python3 (what Orca
          # resolves). Also enable the a11y bus — when disabled, NixOS sets
          # NO_AT_BRIDGE=1 / GTK_A11Y=none and Computer Use cannot work.
          # hiPrio: win bin/python3 collision with bare python3 from dev-pkgs.
          environment.systemPackages = [ (lib.hiPrio orcaComputerUsePython) ];
          services.gnome.at-spi2-core.enable = true;
        };

        darwin = {
          homebrew = {
            # Bare `orca` is Plotly; always use the stablyai tap.
            taps = [
              {
                name = "stablyai/orca";
                trusted = true;
              }
            ];
            casks = [
              {
                name = "stablyai/orca/orca";
                trusted = true;
              }
            ];
          };
        };
      })

      (lib.mkIf (cfg.skills != [ ]) {
        my.programs.agents.skill-dirs = lib.listToAttrs (
          map
            (name: {
              inherit name;
              value = mkOrcaSkillDir name;
            })
            cfg.skills
        );
      })

      (lib.mkIf (cfg.plugins != [ ]) {
        home-manager.users.${env.user} =
          { lib, ... }:
          {
            # Best-effort: needs a live Orca host that exposes plugins (not orcad).
            # Never `exit` here — this snippet is inlined into HM activate; exit
            # aborts linkGeneration / sd-switch (e.g. telegram user units).
            home.activation.installOrcaPlugins = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
              export ORCA_USER_DATA_PATH=${lib.escapeShellArg orcaUserData}
              orca_bin=${lib.escapeShellArg orcaCli}
              if [ ! -x "$orca_bin" ]; then
                orca_bin=$(command -v "$orca_bin" 2>/dev/null || true)
              fi
              if [ -z "$orca_bin" ]; then
                echo "orca.plugins: CLI not found; skip"
              else
                list_json=$("$orca_bin" plugin list --json 2>/dev/null || true)
                if ! printf '%s' "$list_json" | ${jqBin} -e '.ok == true' >/dev/null 2>&1; then
                  msg=$(printf '%s' "$list_json" | ${jqBin} -r '.error.message // "plugin list failed"' 2>/dev/null || echo "plugin list failed")
                  echo "orca.plugins: skip ($msg). Needs desktop Electron Orca; headless orcad has no plugin service."
                else
                  $DRY_RUN_CMD "$orca_bin" plugin system on --json >/dev/null 2>&1 || true

                  for id in ${lib.escapeShellArgs cfg.plugins}; do
                    installed=$(printf '%s' "$list_json" | ${jqBin} -r --arg id "$id" '
                      [.result.plugins[]?
                        | select(.id == $id or .pluginKey == $id or .key == $id or .plugin_id == $id)
                        | .id // .pluginKey // .key // empty
                      ] | first // empty
                    ')
                    if [ -n "$installed" ]; then
                      echo "orca.plugins: $id already installed"
                      continue
                    fi
                    echo "orca.plugins: installing $id"
                    # Soft-fail: do not abort home-manager activation if Orca rejects install.
                    $DRY_RUN_CMD "$orca_bin" plugin install "$id" --json \
                      || echo "orca.plugins: failed to install $id" >&2
                    list_json=$("$orca_bin" plugin list --json 2>/dev/null || printf '%s' "$list_json")
                  done
                fi
              fi
            '';
          };
      })

      # selectPlatform (not mkIf + platform): Darwin has no networking.firewall /
      # linger, and inactive mkIf defs still require those options to exist.
      (lib.mkIf serve.enable (env.selectPlatform {
        linux = {
          # Keep the user service up without an interactive login (headless mara).
          users.users.${env.user}.linger = true;

          networking.firewall.interfaces."tailscale0".allowedTCPPorts = lib.mkIf serve.open-firewall [
            serve.port
          ];

          home-manager.users.${env.user} = {
            home.packages = lib.optional (!serve.server-mode.enable) serve.package;
            systemd.user.services.server-mode-boot = lib.mkIf serve.server-mode.enable {
              Unit = {
                Description = "Turn server mode on at boot";
                # Only headless: a switch from a desktop session must not blank the displays.
                ConditionPathExists = "!%t/hypr";
              };
              Service = {
                Type = "oneshot";
                RemainAfterExit = true;
                ExecStart = "/run/current-system/sw/bin/server-mode on";
              };
              Install.WantedBy = [ "default.target" ];
            };
            # Holds orca-serve down while the desktop app runs, then restarts it.
            systemd.user.services.orca-desktop-takeover = lib.mkIf serve.server-mode.enable {
              Unit = {
                Description = "Desktop Orca has taken over from orca-serve";
                Conflicts = [ "orca-serve.service" ];
                After = [ "orca-serve.service" ];
              };
              Service = {
                ExecStart = "${takeover} watch";
                ExecStopPost = "${pkgs.systemd}/bin/systemctl --user start --no-block orca-serve.service";
              };
            };
            systemd.user.services.orca-serve = {
              Unit = {
                Description = "Orca headless runtime (orca-server / orcad)";
                Documentation = [
                  "https://orca.dev/docs/remote-servers"
                ];
                After = [ "network-online.target" ];
                Wants = [ "network-online.target" ];
                # Default burst is 5 starts in 10s. Disable it so a full disk
                # cannot make systemd give up. RestartSec spaces the retries.
                StartLimitIntervalSec = 0;
              };
              Service = {
                Type = "simple";
                # Match upstream `orca serve service install`: supervise + no pairing
                # in the unit log. Pair with `orca-serve pair` (server mode: `orca pair`)
                # while this is running.
                # orca-server tarball (plain Node; desktop Electron is separate).
                Environment = [
                  "ORCA_USER_DATA_PATH=${orcaUserData}"
                ];
                ExecStart =
                  if serve.server-mode.enable then
                    "${desktopServe}"
                  else
                    lib.escapeShellArgs ([ (lib.getExe serve.package) ] ++ serveArgs);
                # on-failure ignores exit 0. The in-process supervisor does that
                # when it gives up (ENOSPC on mkdtemp), so the unit stayed dead.
                # always brings it back. systemctl stop / appctl off still stick:
                # an explicit stop is not a restart.
                Restart = "always";
                RestartSec = "3min";
                TimeoutStopSec = 30;
                # First start / artifact hydrate can be slow.
                TimeoutStartSec = 120;
              };
              Install.WantedBy = [ "default.target" ];
            };
          };

          my.services.appctl.services.orca = {
            description = "Orca headless runtime";
            units = [ "orca-serve.service" ];
            scope = "user";
            inherit (env) user;
            oomScoreAdjust = config.my.services.appctl.agentRuntimeOomScoreAdjust;
          };
        };
      }))
    ]
  );
}
