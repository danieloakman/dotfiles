# Dotfiles glue for github:jordangarrison/grok-bot-flake.
# Grok Bot desktop agent (unfree); not in nixpkgs yet.
{ config, lib, pkgs, env, inputs, ... }:
let
  cfg = config.my.programs.grok-bot;
  grokBotPackage = inputs.grok-bot.packages.${pkgs.stdenv.hostPlatform.system}.default;

  # Bearer token is read at runtime and passed to curl on stdin (`-H @-`),
  # never as an argv element. GROKBOT_WEBHOOK_SECRET_FILE overrides secretFile.
  msgCli = pkgs.writeShellApplication {
    name = "msg-grokbot";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    meta.description = "Post a message to Daniel's Grok Bot assistants";
    text = ''
      URL=${lib.escapeShellArg cfg.msgCli.webhookUrl}
      to=darrow
      subject=""
      priority=normal
      from="''${ORCA_BOT_NAME:-orca-agent}"

      usage() {
        printf '%s\n' \
          'Usage: msg-grokbot [--to darrow|mustang|sevro|ragnar|roque|daniel] [--subject S] [--priority high|normal] [--from NAME] MESSAGE...' \
          '       echo "message" | msg-grokbot --to ragnar'
      }

      while [[ $# -gt 0 ]]; do
        case "$1" in
          --to)
            [[ $# -ge 2 ]] || {
              echo "missing value for --to" >&2
              exit 1
            }
            to="$2"
            shift 2
            ;;
          --subject)
            [[ $# -ge 2 ]] || {
              echo "missing value for --subject" >&2
              exit 1
            }
            subject="$2"
            shift 2
            ;;
          --priority)
            [[ $# -ge 2 ]] || {
              echo "missing value for --priority" >&2
              exit 1
            }
            priority="$2"
            shift 2
            ;;
          --from)
            [[ $# -ge 2 ]] || {
              echo "missing value for --from" >&2
              exit 1
            }
            from="$2"
            shift 2
            ;;
          -h | --help)
            usage
            exit 0
            ;;
          --)
            shift
            break
            ;;
          *)
            break
            ;;
        esac
      done

      if [[ $# -gt 0 ]]; then
        msg="$*"
      else
        msg="$(cat)"
      fi
      [[ -n "$msg" ]] || {
        echo "empty message" >&2
        exit 1
      }

      case "$to" in
        darrow | mustang | sevro | ragnar | roque | daniel) ;;
        *)
          echo "invalid --to: $to (expected darrow, mustang, sevro, ragnar, roque, or daniel)" >&2
          exit 1
          ;;
      esac

      case "$priority" in
        high | normal) ;;
        *)
          echo "invalid --priority: $priority (expected high or normal)" >&2
          exit 1
          ;;
      esac

      if [[ -n ''${GROKBOT_WEBHOOK_SECRET_FILE:-} ]]; then
        SECRET_FILE="$GROKBOT_WEBHOOK_SECRET_FILE"
      else
        SECRET_FILE="${cfg.msgCli.secretFile}"
      fi

      [[ -r "$SECRET_FILE" ]] || {
        echo "secret file not readable: $SECRET_FILE" >&2
        exit 1
      }

      body=$(jq -n \
        --arg from "$from" \
        --arg to "$to" \
        --arg subject "$subject" \
        --arg message "$msg" \
        --arg priority "$priority" \
        '{from:$from,to:$to,subject:$subject,message:$message,priority:$priority}')

      printf 'Authorization: Bearer %s\n' "$(cat "$SECRET_FILE")" |
        curl -sS -f -X POST "$URL" \
          -H @- \
          -H 'Content-Type: application/json' \
          --data-binary "$body" \
          -o /dev/null \
          -w '%{http_code}\n'
    '';
  };
in
{
  options.my.programs.grok-bot = {
    enable = lib.mkEnableOption ''
      Install Grok Bot (xAI desktop agent). Package from jordangarrison/grok-bot-flake;
      Home Manager so the .desktop entry is on XDG_DATA_DIRS for sand:// / grokbot:// login.
    '';

    package = lib.mkOption {
      type = lib.types.package;
      default = grokBotPackage;
      defaultText = lib.literalExpression "inputs.grok-bot.packages.\${pkgs.stdenv.hostPlatform.system}.default";
      description = "Grok Bot package.";
    };

    msgCli = {
      enable = lib.mkEnableOption ''
        Install msg-grokbot, a CLI that posts {from,to,subject,message,priority}
        to a Grok Bot automation webhook. Enabled on its own; the desktop app
        is not required.
      '';

      webhookUrl = lib.mkOption {
        type = lib.types.str;
        default = "https://api2.cursor.sh/automations/webhook/cf380ac6-ca0e-5102-a844-48f27800399f";
        description = "Webhook URL msg-grokbot POSTs to (Darrow, Chief of Staff).";
      };

      secretFile = lib.mkOption {
        type = lib.types.str;
        default = "\$HOME/.config/grokbot/darrow-webhook-secret";
        defaultText = lib.literalExpression ''"$HOME/.config/grokbot/darrow-webhook-secret"'';
        description = ''
          Bearer-token file, read at runtime. `$HOME` is expanded by the shell
          when the command runs. `GROKBOT_WEBHOOK_SECRET_FILE` overrides this
          path. The token is never placed on a command line. On Mara the file
          is populated from pass entry `grokbot/darrow-webhook`.
        '';
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      home-manager.users.${env.user}.home.packages = [ cfg.package ];
    })
    (lib.mkIf cfg.msgCli.enable {
      home-manager.users.${env.user}.home.packages = [ msgCli ];
      # Store only (not global). Orca bots install it with `agent-skills install msg-grokbot`.
      my.programs.agents.skill-dirs.msg-grokbot = lib.mkIf config.my.programs.agents.enable ./agents/msg-grokbot;
    })
  ];
}
