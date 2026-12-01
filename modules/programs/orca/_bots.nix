# Nix-managed content for Orca bots (SOUL block, memory, skills, Claude settings).
#
# Orca owns bot existence (sqlite) and bot.json/AGENTS.md/CLAUDE.md/MEMORY.md.
# Bots cannot be created headlessly: the owner accepts the card from
#   orca bot create --offer --name <Display Name> --purpose "<purpose>"
#
# Orca's create does `mkdir ~/.orca/bots/<slug(name)>` (non-recursive) and on
# EEXIST silently picks `<slug>-2`. So we must NEVER pre-create the folder:
# no home.file entries here, everything is applied by activation, and only
# once `<folder>/bot.json` exists (re-run the host switch after creating the bot).
#
# Adopting a hand-made bot (Pax, Victra, lana/Sefi): the key is the FOLDER name
# (e.g. `lana`, display name "Sefi"). Copy its current SOUL.md text into `soul`
# (the block is appended to the live file; text outside the markers is kept, so
# delete the duplicated original text by hand afterwards), move skills into
# `skills`, then switch. Do not enable an entry before its text is imported.
{ config, lib, pkgs, env, ... }:
let
  cfg = config.my.programs.orca;
  enabledBots = lib.filterAttrs (_: b: b.enable) cfg.bots;

  syncScript = pkgs.writeShellApplication {
    name = "orca-bot-sync";
    runtimeInputs = with pkgs; [ coreutils gawk gnugrep findutils ];
    text = builtins.readFile ./_bot-sync.sh;
  };

  mkSkillFile = botName: n: v:
    if builtins.isPath v || lib.isStorePath v then v
    else pkgs.writeText "orca-bot-${botName}-skill-${n}" v;

  botArgs = name: b:
    let
      soulFile = pkgs.writeText "orca-bot-${name}-soul" ''
        <!-- nix:begin (managed by home-manager; edits inside are overwritten) -->
        ${b.soul}
        <!-- nix:end -->
      '';
      static = lib.mapAttrsToList
        (n: t: "--static ${lib.escapeShellArg "static-${n}=${pkgs.writeText "orca-bot-${name}-static-${n}" t}"}")
        b.staticMemory;
      skills = lib.mapAttrsToList
        (n: v: "--skill ${lib.escapeShellArg "${n}=${mkSkillFile name n v}"}")
        b.skills;
      seed = lib.optional (b.memorySeed != "")
        "--seed ${pkgs.writeText "orca-bot-${name}-seed" b.memorySeed}";
      settings = lib.optional (b.claudeSettings != null)
        "--settings ${pkgs.writeText "orca-bot-${name}-claude-settings.json"
          (builtins.toJSON b.claudeSettings)}";
    in
    lib.concatStringsSep " " (
      [
        "--folder ${lib.escapeShellArg name}"
        "--display ${lib.escapeShellArg b.displayName}"
        "--purpose ${lib.escapeShellArg b.purpose}"
      ]
      ++ lib.optional (b.soul != "") "--soul ${soulFile}"
      ++ static ++ skills ++ seed ++ settings
    );

  botModule = { name, ... }: {
    options = {
      enable = lib.mkEnableOption "Nix-managed files for Orca bot folder ${name}";

      displayName = lib.mkOption {
        type = lib.types.str;
        default = name;
        description = ''
          Name shown in Orca (used only for the create-offer hint). Orca's
          folder is the slug of this (lowercase alnum + dashes), which must
          equal the attribute key.
        '';
      };

      purpose = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Purpose line for the `orca bot create --offer` hint printed when the bot is missing.";
      };

      soul = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = ''
          Text of the Nix-managed block in the bot's real, writable SOUL.md.
          Rewritten atomically on activation between nix:begin/nix:end markers;
          everything outside the markers is left alone. Empty = untouched.
        '';
      };

      staticMemory = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
        description = ''
          Read-only topic files: key `x` becomes `memory/static-x.md` (store
          symlink). Only top-level memory/*.md is seen by Orca; keep each small.
        '';
      };

      memorySeed = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = ''
          Lines appended to MEMORY.md ONCE (only lines not already present; the
          file stays a real, Orca-owned file). Never removed or rewritten later.
          Use markdown list lines (`- [Title](memory/static-x.md) - hook`).
        '';
      };

      skills = lib.mkOption {
        type = lib.types.attrsOf (lib.types.either lib.types.str lib.types.path);
        default = { };
        description = ''
          name -> SKILL.md content (string, needs name+description frontmatter)
          or a path to a SKILL.md file. skills/ and skills/<name>/ stay real
          directories; only SKILL.md is a store symlink.
        '';
      };

      claudeSettings = lib.mkOption {
        type = lib.types.nullOr lib.types.attrs;
        default = null;
        description = ''
          Contents of `<bot>/.claude/settings.json` (project settings in the
          bot's cwd), written as a real file. Claude Code enforces `permissions.deny`
          itself in any permission mode; Orca does not manage this file.
          Not verified live that Orca's chat runner launches with this cwd.
        '';
      };
    };
  };
in
{
  options.my.programs.orca.bots = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule botModule);
    default = { };
    description = "Orca bots whose SOUL/memory/skills/settings are Nix-managed (keyed by FOLDER name).";
  };

  config = lib.mkIf (cfg.enable && enabledBots != { }) {
    assertions = lib.mapAttrsToList
      (name: _: {
        assertion = builtins.match "[a-z0-9-]{1,32}" name != null;
        message = "my.programs.orca.bots.${name}: key must be an Orca folder name (lowercase, digits, dashes).";
      })
      enabledBots;

    home-manager.users.${env.user} = { lib, ... }: {
      home.activation.syncOrcaBots = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        export ORCA_BOTS_ROOT=${lib.escapeShellArg "${env.home}/.orca/bots"}
        ${lib.concatStringsSep "\n" (lib.mapAttrsToList
          (name: b: "$DRY_RUN_CMD ${lib.getExe syncScript} ${botArgs name b} || echo \"orca.bots: ${name} sync failed\" >&2")
          enabledBots)}
      '';
    };
  };
}
