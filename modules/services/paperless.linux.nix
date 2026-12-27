{ lib, config, pkgs, env, ... }:
let
  cfg = config.my.services.paperless;
  inherit (cfg) port;
  hostname = "127.0.0.1";
  user = "paperless";
  localUrl = "http://${hostname}:${toString port}";
  hasApiToken = builtins.hasAttr "paperless_api_token" (config.sops.secrets or { });
  triageCfg = cfg.triage;
  agentsOn = config.my.programs.agents.enable;
  grokOn = config.my.programs.grok.enable;
  tokenPath = config.sops.secrets.paperless_api_token.path or "/run/secrets/paperless_api_token";
  grokExe = lib.getExe config.my.programs.grok.package;
  dotfilesDir = "${env.home}/repos/personal/dotfiles";

  manageBin = "/run/current-system/sw/bin/paperless-manage";
  # Exact argument strings only (sudoers matches args literally); no wildcards,
  # since Django global options (--settings, --pythonpath) would allow code exec.
  readOnlyManageCmds = [
    "help"
    "help document_sanity_checker"
    "help showmigrations"
    "document_sanity_checker"
    "document_sanity_checker --no-progress-bar"
    "showmigrations"
    "showmigrations --plan"
  ];

  paperlessManageSkill = pkgs.runCommand "paperless-manage-skill" { } ''
    mkdir -p $out
    cp ${./paperless-manage/reference.md} $out/reference.md
    substitute ${./paperless-manage/SKILL.md} $out/SKILL.md \
      --subst-var-by domain ${lib.escapeShellArg cfg.domain} \
      --subst-var-by port ${lib.escapeShellArg (toString port)} \
      --subst-var-by user ${lib.escapeShellArg user}
  '';

  paperlessTriageSkill = pkgs.runCommand "paperless-triage-skill" { } ''
    mkdir -p $out
    cp ${./paperless-triage/reference.md} $out/reference.md
    substitute ${./paperless-triage/SKILL.md} $out/SKILL.md \
      --subst-var-by domain ${lib.escapeShellArg cfg.domain} \
      --subst-var-by port ${lib.escapeShellArg (toString port)} \
      --subst-var-by tag ${lib.escapeShellArg triageCfg.tag} \
      --subst-var-by needsReviewTag ${lib.escapeShellArg triageCfg.needs-review-tag} \
      --subst-var-by threshold ${lib.escapeShellArg (toString triageCfg.threshold)} \
      --subst-var-by maxAge ${lib.escapeShellArg triageCfg.max-age}
  '';

  paperlessTriageRun = pkgs.writeShellApplication {
    name = "paperless-triage-run";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      jq
    ];
    text = ''
      set -euo pipefail

      THRESHOLD=${toString triageCfg.threshold}
      MAX_AGE=${lib.escapeShellArg triageCfg.max-age}
      TAG_NAME=${lib.escapeShellArg triageCfg.tag}
      PAPERLESS_URL=${lib.escapeShellArg localUrl}
      TOKEN_FILE=${lib.escapeShellArg tokenPath}
      DOTFILES_DIR=${lib.escapeShellArg dotfilesDir}
      GROK=${lib.escapeShellArg grokExe}

      if [[ ! -r "$TOKEN_FILE" ]]; then
        echo "paperless-triage: token file not readable: $TOKEN_FILE" >&2
        exit 1
      fi

      TOKEN="$(tr -d '\n' < "$TOKEN_FILE")"
      if [[ -z "$TOKEN" || "$TOKEN" == "REPLACE_ME" ]]; then
        echo "paperless-triage: set a real paperless_api_token in sops (not REPLACE_ME)" >&2
        exit 1
      fi

      auth_hdr=( -H "Authorization: Token ''${TOKEN}" -H "Accept: application/json" )

      # name= is not exact; use name__iexact and still require an exact name match.
      tag_json="$(curl -sSf --get "''${auth_hdr[@]}" \
        --data-urlencode "name__iexact=''${TAG_NAME}" \
        "''${PAPERLESS_URL}/api/tags/")"
      tag_id="$(echo "$tag_json" | jq -r --arg n "$TAG_NAME" \
        '.results[] | select(.name == $n) | .id' | head -n1)"
      if [[ -z "$tag_id" ]]; then
        echo "paperless-triage: tag ''${TAG_NAME} not found; create it and a Document Added workflow" >&2
        exit 0
      fi

      count="$(curl -sSf "''${auth_hdr[@]}" \
        "''${PAPERLESS_URL}/api/documents/?tags__id=''${tag_id}&page_size=1" | jq -r '.count')"

      if [[ -z "$count" || "$count" == "null" ]]; then
        echo "paperless-triage: failed to read document count" >&2
        exit 1
      fi

      if (( count == 0 )); then
        echo "paperless-triage: count=0; skip agent"
        exit 0
      fi

      reason=""
      if (( count >= THRESHOLD )); then
        reason="count=''${count} >= ''${THRESHOLD}"
      else
        oldest_json="$(curl -sSf "''${auth_hdr[@]}" \
          "''${PAPERLESS_URL}/api/documents/?tags__id=''${tag_id}&ordering=added&page_size=1")"
        oldest_added="$(echo "$oldest_json" | jq -r '.results[0].added // empty')"
        if [[ -z "$oldest_added" ]]; then
          echo "paperless-triage: count=''${count} < ''${THRESHOLD}; could not read oldest added; skip" >&2
          exit 0
        fi
        oldest_epoch="$(date -d "$oldest_added" +%s)"
        cutoff_epoch="$(date -d "now - $MAX_AGE" +%s)"
        if (( oldest_epoch <= cutoff_epoch )); then
          reason="oldest added=''${oldest_added} older than ''${MAX_AGE} (count=''${count})"
        else
          echo "paperless-triage: count=''${count} < ''${THRESHOLD} and oldest added=''${oldest_added} within ''${MAX_AGE}; skip agent"
          exit 0
        fi
      fi

      ${config.my.programs.grok.requireLogin}

      echo "paperless-triage: ''${reason}; starting grok"
      export PAPERLESS_URL PAPERLESS_TOKEN_FILE="$TOKEN_FILE"
      # Not a global skill: name the store path so the agent still loads it.
      exec "$GROK" --trust --always-approve \
        --cwd "$DOTFILES_DIR" \
        --background-wait-timeout 600 \
        -p "Read ${paperlessTriageSkill}/SKILL.md and follow that skill exactly. Auto-apply. Process documents with the ''${TAG_NAME} tag (queue count was ''${count}). Prefer http://127.0.0.1 for PAPERLESS_URL if on this host. Token file: \$PAPERLESS_TOKEN_FILE."
    '';
  };
in
{
  options.my.services.paperless = {
    enable = lib.mkEnableOption "Enable the Paperless service";
    port = lib.mkOption {
      type = lib.types.int;
      default = 28981;
    };
    domain = lib.mkOption {
      type = lib.types.str;
      description = "The domain to use for the Paperless service";
    };
    media-dir = lib.mkOption {
      type = lib.types.str;
      description = "The directory to use for the Paperless media files";
    };
    agent-skill.enable = lib.mkEnableOption ''
      Install the paperless-manage skill for AI agents (via my.programs.agents).
    '' // {
      default = true;
    };
    triage = {
      enable = lib.mkEnableOption ''
        Install the paperless-triage skill and a user timer that runs grok
        when at least `threshold` documents have the triage tag, or when the
        oldest triage document is older than `max-age`.
      '' // {
        default = true;
      };
      threshold = lib.mkOption {
        type = lib.types.ints.positive;
        default = 10;
        description = "Minimum triage-tagged document count before starting grok.";
      };
      max-age = lib.mkOption {
        type = lib.types.str;
        default = "1 day";
        description = ''
          GNU date relative duration. If the oldest triage-tagged document (by
          `added`) is older than this, run grok even when below threshold.
        '';
      };
      tag = lib.mkOption {
        type = lib.types.str;
        default = "triage";
        description = "Paperless tag name used as the AI triage queue.";
      };
      needs-review-tag = lib.mkOption {
        type = lib.types.str;
        default = "needs-review";
        description = "Tag applied when the agent is uncertain about classification.";
      };
      interval = lib.mkOption {
        type = lib.types.str;
        default = "30min";
        description = "systemd OnUnitActiveSec / OnBootSec interval for the triage count check.";
      };
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      assertions = [
        {
          assertion = cfg.domain != null;
          message = "paperless.domain must be set";
        }
        {
          assertion = cfg.media-dir != null;
          message = "paperless.media-dir must be set";
        }
      ];

      services.paperless = {
        inherit port user;
        enable = true;
        address = hostname;
        inherit (cfg) domain;
        configureTika = true;
        # PAPERLESS_URL limits ALLOWED_HOSTS to the domain and localhost, so
        # local clients (triage, homepage, skills) got HTTP 400.
        settings.PAPERLESS_ALLOWED_HOSTS = hostname;
        # FlakeHub nixpkgs-weekly (d5cc683) predates nixpkgs#587638; torch 2.15
        # fails pythonRuntimeDepsCheck until the weekly pin catches up.
        # Also skip a flaky consumer watch test (3901 passed / 1 failed locally).
        package = pkgs.paperless-ngx.overrideAttrs (old: {
          pythonRelaxDeps = (old.pythonRelaxDeps or [ ]) ++ [ "torch" ];
          disabledTests = (old.disabledTests or [ ]) ++ [
            "test_ignores_event_for_already_queued_file"
          ];
        });
      };

      # Default Gotenberg :3000 collides with Docker Grafana on mara
      # (Paperless then hits Grafana's /login 302). Stay on loopback;
      # avoid the usual 3000/3001 dev-server range.
      services.gotenberg.port = 18765;

      users.users.${user}.extraGroups = [ "storage" ];

      # Passwordless read-only paperless-manage for the user bots run as.
      security.sudo.extraRules = [{
        users = [ env.user ];
        runAs = "${user}:${user}";
        commands = map
          (args: {
            command = "${manageBin} ${args}";
            options = [ "NOPASSWD" ];
          })
          readOnlyManageCmds;
      }];

      services.tailscale.serve.services.paperless = {
        endpoints."tcp:443" = "http://${hostname}:${toString port}";
      };

      my.services.appctl.services.paperless = {
        description = "Paperless document management";
        units = [
          "paperless-web.service"
          "paperless-consumer.service"
          "paperless-scheduler.service"
          "paperless-task-queue.service"
          "redis-paperless.service"
          "gotenberg.service"
        ];
        memoryHigh = "2G";
        oomScoreAdjust = 350;
      };

      my.services.homepage.services."Paperless" = {
        description = "Document management";
        href = "https://paperless.dinosaur-crocodile.ts.net";
        group = "Documents";
        icon = "paperless-ngx.png";
        widget = {
          type = "paperlessngx";
          url = "http://127.0.0.1:${toString port}";
          username = "{{HOMEPAGE_FILE_PAPERLESS_USERNAME}}";
          password = "{{HOMEPAGE_FILE_PAPERLESS_PASSWORD}}";
          fields = [
            "total"
            "inbox"
          ];
        };
      };

      my.programs.agents.skill-dirs.paperless-manage = lib.mkIf
        (cfg.agent-skill.enable && agentsOn)
        paperlessManageSkill;
    }

    (lib.mkIf triageCfg.enable {
      assertions = [
        {
          assertion = agentsOn;
          message = "my.services.paperless.triage.enable requires my.programs.agents.enable.";
        }
        {
          assertion = grokOn;
          message = "my.services.paperless.triage.enable requires my.programs.grok.enable.";
        }
        {
          assertion = hasApiToken;
          message = "my.services.paperless.triage.enable requires sops secret paperless_api_token.";
        }
      ];

      my.programs.agents.skill-dirs.paperless-triage = lib.mkIf agentsOn paperlessTriageSkill;

      users.users.${env.user}.linger = true;

      home-manager.users.${env.user} = {
        home.packages = [ paperlessTriageRun ];

        systemd.user.services.paperless-triage = {
          Unit = {
            Description = "Paperless AI triage (grok when queue >= ${toString triageCfg.threshold} or oldest > ${triageCfg.max-age})";
            After = [ "network-online.target" ];
          };
          Service = {
            Type = "oneshot";
            ExecStart = lib.getExe paperlessTriageRun;
            # oneshot defaults to no timeout; bound a hung agent run.
            TimeoutStartSec = "30min";
          };
        };

        systemd.user.timers.paperless-triage = {
          Unit.Description = "Check Paperless triage queue for grok classification";
          Timer = {
            OnBootSec = triageCfg.interval;
            OnUnitActiveSec = triageCfg.interval;
            Persistent = true;
          };
          Install.WantedBy = [ "timers.target" ];
        };
      };
    })
  ]);
}
