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

  # `auto` is the X Premium / SuperGrok router. A named catalog id (grok-4.7 and
  # the rest) is extra usage. Pi only keeps a saved default when getModel finds
  # it; `auto` is not in the vendored xAI catalog, so activation registers it
  # on provider `xai`. Pi then copies that provider's api and baseUrl.
  defaultModel = "auto";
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
      default = defaultModel;
      description = ''
        `defaultModel` in `~/.pi/agent/settings.json`.
        `auto` stays on included X Premium / SuperGrok usage. Named catalog
        ids (grok-4.3, grok-4.5, grok-4.6, grok-4.7) are extra usage.
        When this is `auto`, activation also registers that id in
        `~/.pi/agent/models.json` so Pi does not fall back to grok-4.7.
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

          # Register `auto` without dropping other models.json entries. Pi reads
          # this file and does not write it; keep it a real file so it stays editable.
          if [ "$model" = auto ]; then
            modelsPath=${env.home}/.pi/agent/models.json
            if [ -L "$modelsPath" ]; then
              $DRY_RUN_CMD rm -f "$modelsPath"
            fi
            tmp=$($DRY_RUN_CMD mktemp)
            if [ -f "$modelsPath" ]; then
              ${lib.getExe pkgs.jq} \
                '.providers //= {}
                 | .providers.xai //= {}
                 | .providers.xai.models = (
                     ((.providers.xai.models // []) | map(select(.id != "auto")))
                     + [{id: "auto", name: "Auto"}]
                   )' "$modelsPath" > "$tmp"
            else
              ${lib.getExe pkgs.jq} -n \
                '{providers: {xai: {models: [{id: "auto", name: "Auto"}]}}}' > "$tmp"
            fi
            $DRY_RUN_CMD mv "$tmp" "$modelsPath"
          fi
        '';
      };
  };
}
