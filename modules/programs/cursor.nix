{ lib
, pkgs
, config
, env
, ...
}:
let
  cfg = config.my.programs.cursor;
  attributionJson = builtins.toJSON {
    attributeCommitsToAgent = cfg.agent.cli-config.attribution.attribute-commits-to-agent;
    attributePRsToAgent = cfg.agent.cli-config.attribution.attribute-prs-to-agent;
  };

  hasCursorApiKeyLinux =
    env.platform == "linux" && builtins.hasAttr "cursor_api_key" (config.sops.secrets or { });

  cursorApiKeyPath =
    if hasCursorApiKeyLinux then config.sops.secrets.cursor_api_key.path else null;

  # Key-injecting wrapper (`cursor-agent` + `agent`) used for interactive and
  # headless use alike.
  keyWrapper = pkgs.writeShellScriptBin "cursor-agent" (
    env.selectPlatform {
      linux =
        if hasCursorApiKeyLinux then
          ''
            export CURSOR_API_KEY="$(< ${cursorApiKeyPath})"
            exec ${lib.getExe pkgs.cursor-cli} "$@"
          ''
        else
          ''
            echo "cursor-agent: cursor_api_key sops secret is not configured on this host" >&2
            exit 1
          '';
      darwin = ''
        export CURSOR_API_KEY="$(pass api_keys/personal/cursor_ai)"
        exec ${lib.getExe pkgs.cursor-cli} "$@"
      '';
    }
  );

  apiKeyPackage = pkgs.symlinkJoin {
    name = "cursor-agent-with-key";
    paths = [ keyWrapper ];
    postBuild = "ln -s cursor-agent $out/bin/agent";
    meta.mainProgram = "cursor-agent";
  };

  agentPackage = apiKeyPackage;
  agentBin = lib.getExe agentPackage;
in
{
  options.my.programs.cursor = {
    enable = lib.mkEnableOption "Enable the Cursor code editor";

    agent = {
      enable = lib.mkEnableOption ''
        Install the Cursor CLI (`cursor-agent` / `agent`) wrapped to inject
        `CURSOR_API_KEY` (Linux sops / Darwin pass).
      '';

      cli-config = {
        attribution = {
          attribute-commits-to-agent = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = ''
              When false, the Cursor CLI agent will not add "Made with Cursor"
              trailers to commits. Maps to `attribution.attribute-commits-to-agent`
              in `~/.cursor/cli-config.json`.
            '';
          };
          attribute-prs-to-agent = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = ''
              When false, the Cursor CLI agent will not add attribution footers
              to pull requests. Maps to `attribution.attribute-prs-to-agent` in
              `~/.cursor/cli-config.json`.
            '';
          };
        };
      };

      package = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        visible = false;
        description = "Key-injecting cursor-agent wrapper installed on PATH (same as apiKeyPackage).";
      };

      apiKeyPackage = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        visible = false;
        description = ''
          cursor-agent wrapper that exports CURSOR_API_KEY (Linux sops /
          Darwin pass). On PATH; headless modules pin it with lib.getExe.
        '';
      };

      hasApiKey = lib.mkOption {
        type = lib.types.bool;
        readOnly = true;
        visible = false;
        description = "Whether apiKeyPackage can resolve a key on this host.";
      };
    };
  };

  config = lib.mkMerge [
    {
      my.programs.cursor.agent.package = agentPackage;
      my.programs.cursor.agent.apiKeyPackage = apiKeyPackage;
      # Darwin uses pass at runtime; treat as available when agent is relevant.
      my.programs.cursor.agent.hasApiKey = env.platform == "darwin" || hasCursorApiKeyLinux;

      my.programs.cursor.agent.enable = lib.mkDefault (
        cfg.enable
        || (
          (config.my.programs.opencode.enable or false)
          && (config.my.programs.opencode.providers.cursor.enable or false)
        )
        || (
          (config.my.programs.agents.sandbox.enable or false)
          && (config.my.programs.agents.sandbox.agents.cursor.enable or false)
        )
      );
    }
    (lib.mkIf cfg.agent.enable {
      home-manager.users.${env.user} =
        { lib, ... }:
        {
          home.packages = [ agentPackage ];

          # Cursor's updater drops `agent` / `cursor-agent` into ~/.local/bin
          # (ahead of nix-profile). Own those names with the key-injecting wrapper,
          # and prepend the store bin if Cursor overwrites symlinks.
          home.sessionPath = lib.mkBefore [ "${agentPackage}/bin" ];
          home.file.".local/bin/cursor-agent" = {
            source = agentBin;
            force = true;
          };
          home.file.".local/bin/agent" = {
            source = agentBin;
            force = true;
          };

          # Keep the login-auth dir present and private (fallback if no key).
          home.activation.ensureCursorAuthDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            $DRY_RUN_CMD mkdir -p ${env.home}/.config/cursor
            $DRY_RUN_CMD chmod 700 ${env.home}/.config/cursor
          '';

          # The updater rewrites the ~/.local/bin symlinks between switches.
          # Re-point them at the wrapper whenever they change.
          systemd.user.services.cursor-agent-pin = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
            Unit = {
              Description = "Pin ~/.local/bin cursor-agent/agent to the key wrapper";
              # Updater churn must not trip the start-rate limit.
              StartLimitIntervalSec = 0;
            };
            # Also repair at login, not only on path changes.
            Install.WantedBy = [ "default.target" ];
            Service = {
              Type = "oneshot";
              ExecStart = "${pkgs.writeShellScript "cursor-agent-pin" ''
                for n in agent cursor-agent; do
                  p=${env.home}/.local/bin/$n
                  [ "$(${pkgs.coreutils}/bin/readlink "$p" 2>/dev/null)" = "${agentBin}" ] \
                    || ${pkgs.coreutils}/bin/ln -sfn ${agentBin} "$p"
                done
              ''}";
            };
          };
          systemd.user.paths.cursor-agent-pin = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
            Unit.Description = "Watch ~/.local/bin for cursor updater rewrites";
            Path = {
              PathChanged = "${env.home}/.local/bin";
              Unit = "cursor-agent-pin.service";
            };
            Install.WantedBy = [ "default.target" ];
          };

          home.activation.setCursorCliAttribution = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            $DRY_RUN_CMD mkdir -p ${env.home}/.cursor
            cfgPath=${env.home}/.cursor/cli-config.json
            attribution='${attributionJson}'
            if [ -f "$cfgPath" ]; then
              tmp=$($DRY_RUN_CMD mktemp)
              ${lib.getExe pkgs.jq} --argjson attribution "$attribution" '.attribution = $attribution' "$cfgPath" > "$tmp"
              $DRY_RUN_CMD mv "$tmp" "$cfgPath"
            else
              $DRY_RUN_CMD ${lib.getExe pkgs.jq} -n --argjson attribution "$attribution" \
                '{ attribution: $attribution, permissions: { allow: [], deny: [] }, version: 1 }' > "$cfgPath"
            fi
          '';
        };
    })
    (lib.mkIf cfg.enable (
      env.selectPlatform {
        linux = {
          environment.systemPackages = [
            pkgs.code-cursor
          ];
        };
        darwin.homebrew.casks = [
          "cursor"
          # "cursor-cli" # boethiah can't install and use this for some reason.
        ];
      }
    ))
  ];
}
