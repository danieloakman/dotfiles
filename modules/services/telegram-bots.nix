# Dotfiles glue for telegram-bots (evolved from agent-telegram-bot).
#
# Host values and sops stay here; systemd units live in upstream
# homeManagerModules.default → services.telegram-bots.instances.
{ config, lib, pkgs, env, inputs, gws, system, bun2nix, ... }:
let
  cfg = config.my.services.telegram-bots;
  telegramBotsPackage =
    inputs.telegram-bots.packages.${pkgs.stdenv.hostPlatform.system}.default;

  # The packaged CLI's main program is orca-ide; the daemon runs getExe of
  # orca.package, so wrap `orca` and point it at the user's Orca data dir.
  orcaCliPackage = pkgs.writeShellScriptBin "orca" ''
    export ORCA_USER_DATA_PATH=''${ORCA_USER_DATA_PATH:-${env.home}/.config/orca}
    exec ${lib.getExe' config.my.programs.orca.package "orca"} "$@"
  '';

  runnableModule = {
    options = {
      package = lib.mkOption {
        type = lib.types.package;
        description = "Executable (typically writeShellScriptBin / writeShellApplication).";
      };
      timeoutSec = lib.mkOption {
        type = lib.types.ints.positive;
        default = 60;
        description = "Kill the process group after this many seconds.";
      };
      env = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
        description = "Extra environment for this runner only.";
      };
    };
  };

  commandModule = {
    options = {
      description = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "setMyCommands / help text.";
      };
      aliases = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Alternate slash names (e.g. calendar for cal).";
      };
      package = lib.mkOption {
        type = lib.types.package;
        description = "Executable for this slash command.";
      };
      timeoutSec = lib.mkOption {
        type = lib.types.ints.positive;
        default = 60;
      };
      env = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
      };
    };
  };

  orcaModule = {
    options = {
      bot = lib.mkOption {
        type = lib.types.str;
        example = "BrownFam";
        description = "Orca bot name that receives handoffs (`--to bot:<name>`).";
      };
      package = lib.mkOption {
        type = lib.types.package;
        default = orcaCliPackage;
        defaultText = lib.literalExpression "wrapper around the `orca` CLI of my.programs.orca.package (sets ORCA_USER_DATA_PATH)";
        description = "Orca CLI package; its main program is run by the daemon.";
      };
      timeoutSec = lib.mkOption {
        type = lib.types.ints.positive;
        default = 30;
        description = "Kill each Orca CLI call after this many seconds.";
      };
      sendDirs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Extra absolute directories the bot may send files from (besides the attachments dir).";
      };
      ack = lib.mkOption {
        type = lib.types.enum [ "none" "typing" ];
        default = "none";
        description = "Immediate acknowledgement while the message is queued to Orca: `typing` sends a Telegram typing indicator.";
      };
    };
  };

  instanceModule = { name, ... }: {
    options = {
      enable = lib.mkEnableOption "telegram-bots instance ${name}";

      token-secret = lib.mkOption {
        type = lib.types.str;
        default = "${name}_telegram_bot_token";
        defaultText = lib.literalExpression "\"\${name}_telegram_bot_token\"";
        description = "sops secret name holding the Bot API token.";
      };

      chat-ids = lib.mkOption {
        type = lib.types.listOf lib.types.int;
        default = [ ];
        description = "Outbound notify/ask chat ids (first is primary).";
      };

      allowed-user-ids = lib.mkOption {
        type = lib.types.listOf lib.types.int;
        default = [ ];
        description = "Users allowed to answer asks / run commands. Empty = any.";
      };

      allowed-chat-ids = lib.mkOption {
        type = lib.types.listOf lib.types.int;
        default = [ ];
        description = "Inbound chat allowlist. Empty = all chats.";
      };

      guest-mode = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Handle BotFather guest mentions.";
      };

      timezone = lib.mkOption {
        type = lib.types.str;
        default = "UTC";
      };

      context = lib.mkOption {
        type = lib.types.attrs;
        default = { };
        description = "Opaque JSON for command runners (TELEGRAM_BOTS_CONTEXT).";
      };

      features.builtinHelp = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Auto-handle /help from command descriptions.";
      };

      defaultCommand = lib.mkOption {
        type = lib.types.nullOr (lib.types.submodule runnableModule);
        default = null;
        description = "Optional runner for free-form messages (no leading /).";
      };

      callbackCommand = lib.mkOption {
        type = lib.types.nullOr (lib.types.submodule runnableModule);
        default = null;
        description = "Optional runner for inline button presses (Auto-confirm / Confirm / Undo).";
      };

      orca = lib.mkOption {
        type = lib.types.nullOr (lib.types.submodule orcaModule);
        default = null;
        description = ''
          Route free-form messages from allowed users in private chats to an
          Orca bot instead of running defaultCommand. Slash commands still run.
          Requires non-empty allowed-user-ids; exclusive with defaultCommand
          and callbackCommand.
        '';
      };

      commands = lib.mkOption {
        type = lib.types.attrsOf (lib.types.submodule commandModule);
        default = { };
        description = "Slash commands (key = primary name, no leading /).";
      };

      extraEnvironment = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
        description = "Extra environment variables for the daemon unit.";
      };
    };
  };

  enabledInstances = lib.filterAttrs (_: inst: inst.enable) cfg.instances;
  orcaInstances = lib.filterAttrs (_: inst: inst.orca != null) enabledInstances;
  orcaBotDir = inst: ".orca/bots/${lib.toLower inst.orca.bot}";
  telegramMsgSkill =
    inputs.telegram-bots.packages.${pkgs.stdenv.hostPlatform.system}.telegram-msg-skill;
  askDanSkill =
    inputs.telegram-bots.packages.${pkgs.stdenv.hostPlatform.system}.ask-dan-skill;

  brownFamEnabled =
    lib.attrByPath [ "instances" "brown-fam" "enable" ] false cfg;

  brownFamScripts =
    if env.platform == "linux" then
      pkgs.callPackage ./telegram-bots/_brown-fam.nix
        {
          expensesSpreadsheet = lib.getExe'
            (pkgs.callPackage ../programs/bun-scripts.linux/_package.nix {
              inherit bun2nix;
            }) "expenses-spreadsheet";
          gwsExe = lib.getExe gws.packages.${system}.default;
          cursorAgentExe = lib.getExe config.my.programs.cursor.agent.apiKeyPackage;
          telegramBotsExe = lib.getExe cfg.package;
          credentialsFile = "${env.home}/Sync/secrets/google/gws_credentials.json";
        }
    else
      { };
in
{
  imports = [
    (lib.mkRemovedOptionModule [ "my" "services" "agent-telegram-bot" ] ''
      Use my.services.telegram-bots.instances.<name> instead
      (e.g. instances.agent with chat-ids / allowed-user-ids / token-secret).
    '')
    (lib.mkRemovedOptionModule [ "my" "services" "fam-telegram-bot" ] ''
      Family guest bot is my.services.telegram-bots.instances.brown-fam
      (guest-mode, token-secret = "fam_telegram_bot_token", Nix command scripts).
    '')
    (lib.mkRemovedOptionModule [ "my" "services" "telegram-bot" ] ''
      Use my.services.telegram-bots.instances.brown-fam instead.
    '')
  ];

  options.my.services.telegram-bots = {
    package = lib.mkOption {
      type = lib.types.package;
      default = telegramBotsPackage;
      defaultText = lib.literalExpression "inputs.telegram-bots.packages.\${pkgs.stdenv.hostPlatform.system}.default";
      description = "telegram-bots package.";
    };

    instances = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule instanceModule);
      default = { };
      description = ''
        Telegram bot instances. Attr key is the instance id for
        `telegram-bots --instance <name> notify|ask|ping`.
      '';
    };

    brownFamScripts = lib.mkOption {
      type = lib.types.attrsOf lib.types.package;
      readOnly = true;
      description = ''
        Packages for instances.brown-fam slash commands (expense, task, cal).
      '';
    };
  };

  config = lib.mkMerge [
    {
      my.services.telegram-bots.brownFamScripts = brownFamScripts;
    }
    (lib.mkIf (enabledInstances != { }) (env.selectPlatform {
      linux = {
        assertions = lib.concatLists
          (lib.mapAttrsToList
            (name: inst: lib.optionals (inst.orca != null) [
              {
                assertion = inst.allowed-user-ids != [ ];
                message = "my.services.telegram-bots.instances.${name}.orca requires non-empty allowed-user-ids.";
              }
              {
                assertion = inst.defaultCommand == null && inst.callbackCommand == null;
                message = "my.services.telegram-bots.instances.${name}.orca is mutually exclusive with defaultCommand and callbackCommand.";
              }
            ])
            enabledInstances) ++ lib.optionals brownFamEnabled [
          {
            assertion = config.my.programs.gws.enable;
            message = "my.services.telegram-bots.instances.brown-fam.enable requires my.programs.gws.enable.";
          }
          {
            assertion = config.my.programs.cursor.agent.enable;
            message = "my.services.telegram-bots.instances.brown-fam.enable requires my.programs.cursor.agent.enable.";
          }
          {
            assertion = config.my.programs.cursor.agent.hasApiKey;
            message = "my.services.telegram-bots.instances.brown-fam.enable requires cursor_api_key (apiKeyPackage).";
          }
        ];

        sops.secrets = lib.mapAttrs'
          (name: inst:
            lib.nameValuePair inst.token-secret {
              owner = env.user;
              group = "secrets";
              mode = "0440";
            }
          )
          enabledInstances;

        users.users.${env.user}.linger = true;

        environment.systemPackages = [ cfg.package ];

        home-manager.users.${env.user} = { lib, ... }: {
          imports = [ inputs.telegram-bots.homeManagerModules.default ];

          # Teach each Orca bot the reply protocol. Only SKILL.md is a symlink;
          # the bot dirs stay real so Orca can write beside it.
          home.file = lib.mapAttrs'
            (_: inst: lib.nameValuePair
              "${orcaBotDir inst}/skills/telegram-msg/SKILL.md"
              { source = telegramMsgSkill; })
            orcaInstances
          // lib.mapAttrs'
            (_: inst: lib.nameValuePair
              "${orcaBotDir inst}/skills/ask-dan/SKILL.md"
              { source = askDanSkill; })
            orcaInstances;
          home.activation.telegramBotsOrcaSkillDirs = lib.hm.dag.entryBefore [ "checkLinkTargets" ] ''
            ${lib.concatMapStringsSep "\n" (inst: "mkdir -p \"$HOME/${orcaBotDir inst}/skills/telegram-msg\" \"$HOME/${orcaBotDir inst}/skills/ask-dan\"") (lib.attrValues orcaInstances)}
          '';

          services.telegram-bots = {
            inherit (cfg) package;
            instances = lib.mapAttrs
              (name: inst: {
                enable = true;
                tokenFile = config.sops.secrets.${inst.token-secret}.path;
                chatIds = inst.chat-ids;
                allowedUserIds = inst.allowed-user-ids;
                allowedChatIds = inst.allowed-chat-ids;
                guestMode = inst.guest-mode;
                inherit (inst) timezone;
                inherit (inst) context;
                features.builtinHelp = inst.features.builtinHelp;
                inherit (inst) extraEnvironment;
                inherit (inst) defaultCommand callbackCommand orca;
                inherit (inst) commands;
              })
              enabledInstances;
          };
        };

        my.services.appctl.services.telegram-bots = {
          description = "Telegram bots";
          scope = "user";
          inherit (env) user;
          units = map (name: "telegram-bots-${name}.service") (lib.attrNames enabledInstances);
          memoryHigh = "512M";
          oomScoreAdjust = 300;
        };
      };
    }))
  ];
}
