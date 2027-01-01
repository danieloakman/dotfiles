{ env, inputs, config, lib, pkgs, ... }:
let
  cfg = config.my.programs.claude-code;
  jsonFormat = pkgs.formats.json { };

  # System policy only — Claude never writes here. Keep runtime prefs (effortLevel, theme, …) out.
  managedSettingsFile = jsonFormat.generate "claude-code-managed-settings.json" (
    cfg.managed-settings
    // {
      "$schema" = "https://json.schemastore.org/claude-code-settings.json";
    }
  );
in
{
  options.my.programs.claude-code = {
    enable = lib.mkEnableOption "Enable and configure Claude Code.";

    managed-settings = lib.mkOption {
      inherit (jsonFormat) type;
      default = { };
      description = ''
        Claude Code managed-settings.json (system policy). Merged across modules into
        `/etc/claude-code/managed-settings.json` (Linux) or
        `/Library/Application Support/ClaudeCode/managed-settings.json` (Darwin).
        Do not put user runtime prefs here — those belong in `~/.claude/settings.json`.
      '';
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      my.programs.claude-code.managed-settings = {
        # Avoid telemetry 404s when using claude-local (ANTHROPIC_BASE_URL → local llama-server).
        env.CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1";
        # Experimental Code Mode (needs claude-code >= 2.1.323).
        env.CLAUDE_CODE_EXPERIMENTAL_CODE_MODE = "1";
        # https://code.claude.com/docs/en/settings-reference — "Git and attribution".
        # `attribution` replaced includeCoAuthoredBy in v2.0.62. Empty commit and
        # pr hide the Co-Authored-By trailer and the generated-with PR line;
        # sessionUrl false drops the Claude-Session link. Not `attribution = false`:
        # before v2.1.281 that value is rejected and Claude Code skips this entire
        # managed-settings file. Managed values win over CLAUDE.md instructions.
        attribution = {
          commit = "";
          pr = "";
          sessionUrl = false;
        };
        # Claude Code older than v2.0.62 ignores `attribution` and still reads this.
        # Current versions ignore it once attribution.commit or attribution.pr is set.
        includeCoAuthoredBy = false;
      };

      # Weekly nixpkgs snapshot lags upstream Claude Code releases. Take only claude-code
      # from the `nixpkgs-unstable` tack pin (bump: `tack update nixpkgs-unstable`).
      nixpkgs.overlays = [
        (_final: prev: {
          inherit
            (import inputs.nixpkgs-unstable {
              inherit (prev.stdenv.hostPlatform) system;
              config.allowUnfree = true;
            })
            claude-code
            ;
        })
      ];

      home-manager.users.${env.user} = {
        programs.claude-code = {
          enable = true;
          # Always enable so rules/skills install; Homebrew supplies the binary on Darwin
          # (npm registry is blocked there). Linux HM has its own pkgs (no useGlobalPkgs),
          # so take the system-overlaid package explicitly.
          package = if env.platform == "darwin" then null else pkgs.claude-code;
        };

        # Never manage user settings via HM (EROFS /effort). Policy is managed-settings only.
        home.file."${env.home}/.claude/settings.json".enable = lib.mkForce false;
      };
    }

    (env.selectPlatform {
      linux = {
        environment.etc."claude-code/managed-settings.json".source = managedSettingsFile;
        # Bash tool shell. Docs: CLAUDE_CODE_SHELL takes a bash/zsh path.
        # Login shell stays $SHELL (zsh on these hosts).
        my.programs.claude-code.managed-settings.env.CLAUDE_CODE_SHELL = "/run/current-system/sw/bin/bash";
      };
      # Claude on macOS ignores /etc/claude-code; only this path counts as managed settings.
      darwin = {
        system.activationScripts.extraActivation.text = lib.mkAfter ''
          mkdir -p "/Library/Application Support/ClaudeCode"
          ln -sfn ${managedSettingsFile} "/Library/Application Support/ClaudeCode/managed-settings.json"
        '';
      };
    })
  ]);
}
