# Pi coding agent (CLI `pi`).
# https://pi.dev — upstream earendil-works/pi (badlogic/pi-mono redirects there).
# Package is nixpkgs `pi-coding-agent` (pinned input). Do not vendor a second copy.
#
# ~/.pi/agent/settings.json is rewritten by Pi (/model, /settings, changelog).
# A Home Manager store symlink is read-only and breaks those writes, so activation
# merges defaultProvider/defaultModel into a normal file. auth.json is never managed;
# sign in with `pi` then `/login` (xAI / SuperGrok or X Premium).
#
# Pi loads ~/.pi/agent/AGENTS.md as global instructions and does not expand
# `@~/.claude/rules/…` includes, so the shared git rule (no AI attribution) is
# installed here in full when my.programs.agents is on.
{ env
, config
, lib
, pkgs
, ...
}:
let
  cfg = config.my.programs.pi;

  gitRule = config.my.programs.agents.rules.git or null;
  gitRuleText =
    if gitRule == null then null
    else if builtins.isPath gitRule then builtins.readFile gitRule
    else gitRule;
in
{
  options.my.programs.pi = {
    enable = lib.mkEnableOption ''
      Pi coding agent (`pi`): install nixpkgs `pi-coding-agent` and default it to the xAI subscription
    '';

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.pi-coding-agent;
      defaultText = lib.literalExpression "pkgs.pi-coding-agent";
      description = "Pi package. Defaults to nixpkgs `pi-coding-agent`.";
    };

    defaultProvider = lib.mkOption {
      type = lib.types.str;
      default = "xai";
      description = ''
        `defaultProvider` in `~/.pi/agent/settings.json`.
        `xai` is Pi's SuperGrok / X Premium subscription provider.
      '';
    };

    defaultModel = lib.mkOption {
      type = lib.types.str;
      default = "grok-4.7";
      description = ''
        `defaultModel` in `~/.pi/agent/settings.json`.
        Pi's built-in xAI catalog includes grok-4.3, grok-4.5, grok-4.6, and grok-4.7.
        `grok-4.7` is in the X Premium included usage pool.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.defaultProvider != "";
        message = "my.programs.pi.defaultProvider must not be empty.";
      }
      {
        assertion = cfg.defaultModel != "";
        message = "my.programs.pi.defaultModel must not be empty.";
      }
    ];

    home-manager.users.${env.user} =
      { lib, ... }:
      {
        home.packages = [ cfg.package ];

        home.file = lib.mkIf (gitRuleText != null) {
          ".pi/agent/AGENTS.md".text = gitRuleText;
        };

        # Merge managed keys only. Pi keeps theme, changelog, and anything else it writes.
        # A later switch puts defaultProvider/defaultModel back.
        home.activation.setPiDefaultModel = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          $DRY_RUN_CMD mkdir -p ${env.home}/.pi/agent
          cfgPath=${env.home}/.pi/agent/settings.json
          if [ -L "$cfgPath" ]; then
            $DRY_RUN_CMD rm -f "$cfgPath"
          fi
          provider=${lib.escapeShellArg cfg.defaultProvider}
          model=${lib.escapeShellArg cfg.defaultModel}
          if [ -f "$cfgPath" ]; then
            tmp=$($DRY_RUN_CMD mktemp)
            ${lib.getExe pkgs.jq} --arg provider "$provider" --arg model "$model" \
              '.defaultProvider = $provider | .defaultModel = $model' "$cfgPath" > "$tmp"
            $DRY_RUN_CMD mv "$tmp" "$cfgPath"
          else
            $DRY_RUN_CMD ${lib.getExe pkgs.jq} -n --arg provider "$provider" --arg model "$model" \
              '{ defaultProvider: $provider, defaultModel: $model }' > "$cfgPath"
          fi

          # Drop a stale xAI `auto` model from an earlier activation. `auto` is not
          # an xAI API model. Edit only a writable regular file, and only when that
          # entry is present. An empty `models` list makes Pi reject the provider,
          # so remove that key and any provider object left empty.
          modelsPath=${env.home}/.pi/agent/models.json
          if [ -f "$modelsPath" ] && [ ! -L "$modelsPath" ] && [ -w "$modelsPath" ] \
            && ${lib.getExe pkgs.jq} -e '(.providers.xai.models // []) | any(.id == "auto")' \
              "$modelsPath" >/dev/null 2>&1; then
            tmp=$($DRY_RUN_CMD mktemp)
            ${lib.getExe pkgs.jq} '
              .providers.xai.models |= map(select(.id != "auto"))
              | if (.providers.xai.models | length) == 0 then del(.providers.xai.models) else . end
              | if (.providers.xai | length) == 0 then del(.providers.xai) else . end
              | if (.providers | length) == 0 then del(.providers) else . end
            ' "$modelsPath" > "$tmp"
            $DRY_RUN_CMD mv "$tmp" "$modelsPath"
          fi
        '';
      };
  };
}
