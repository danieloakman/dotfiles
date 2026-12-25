# Periodic vulnix system scan + optional human-signal feed poller.
# New findings go through grok triage before notify (when enabled).
# Notify prefers my.services.telegram-bots.instances.agent notify.
{ config, lib, pkgs, env, ... }:
let
  cfg = config.my.services.vuln-monitor;
  notifyCfg = cfg.notify.telegram;
  feedsCfg = cfg.feeds;
  triageCfg = cfg.triage;

  stateDir = "/var/lib/vuln-monitor";
  seenFile = "${stateDir}/seen.json";
  errorFlag = "${stateDir}/error-notified";
  feedsSeenFile = "${stateDir}/feeds-seen.json";
  feedsErrorFlag = "${stateDir}/feeds-error-notified";
  triageInboxDir = "${stateDir}/triage-inbox";

  # User-owned state shared by root (scan/triage) and the Telegram button handler.
  userDir = "${env.home}/.local/share/vuln-monitor";
  alertsDir = "${userDir}/alerts";
  ignoredFile = "${userDir}/ignored.json";
  prefilterCacheDir = "${userDir}/prefilter-cache";

  grokOn = config.my.programs.grok.enable;
  hasGhToken = builtins.hasAttr "main_gh_token" (config.sops.secrets or { });

  grokExe = lib.getExe config.my.programs.grok.package;
  dotfilesDir = triageCfg.repo;
  worktreeDir = triageCfg.worktree;

  severityFloor =
    {
      critical = 9.0;
      high = 7.0;
      medium = 4.0;
      low = 0.1;
    }.${cfg.min-severity};

  whitelistToml =
    let
      cveLines = map (cve: ''  "${cve}",'') cfg.ignore-cves;
      starSection =
        if cfg.ignore-cves == [ ] then
          ""
        else
          ''
            ["*"]
            cve = [
            ${lib.concatStringsSep "\n" cveLines}
            ]
          '';
      pkgSections = map
        (pname: ''
          ["${pname}"]
        '')
        cfg.ignore-packages;
    in
    pkgs.writeText "vuln-monitor-whitelist.toml" (
      lib.concatStringsSep "\n" ([ starSection ] ++ pkgSections ++ [ cfg.extra-whitelist ])
    );

  telegramBotsExe = lib.getExe config.my.services.telegram-bots.package;
  agentTelegramEnabled =
    lib.attrByPath [ "instances" "agent" "enable" ] false config.my.services.telegram-bots;

  sourcesJsonFile = pkgs.writeText "vuln-monitor-sources.json" (
    builtins.toJSON (
      map
        (s: {
          inherit (s) name url;
        })
        feedsCfg.sources
    )
  );

  keywordsJsonFile = pkgs.writeText "vuln-monitor-keywords.json" (builtins.toJSON feedsCfg.keywords);

  triageSkill = pkgs.runCommand "vuln-monitor-triage-skill" { } ''
    mkdir -p $out
    substitute ${./vuln-monitor-triage/reference.md} $out/reference.md \
      --subst-var-by repo ${lib.escapeShellArg dotfilesDir} \
      --subst-var-by worktree ${lib.escapeShellArg worktreeDir}
    cp ${./vuln-monitor-triage/SKILL.md} $out/SKILL.md
  '';

  # Prefer telegram-bots bridge; optional legacy curl path via token-file.
  notifyScript =
    if notifyCfg.enable && agentTelegramEnabled then
      pkgs.writeShellScript "vuln-monitor-notify" ''
                set -euo pipefail
                msg=$1
                if [ "''${#msg}" -gt 3500 ]; then
                  msg="''${msg:0:3400}

        …truncated…"
                fi
                RUN_USER=${lib.escapeShellArg env.user}
                HOME_DIR=${lib.escapeShellArg env.home}
                # Drop inherited STATE_DIRECTORY so the CLI uses the user daemon socket.
                if ! ${pkgs.util-linux}/bin/runuser -u "$RUN_USER" -- \
                  env -u STATE_DIRECTORY HOME="$HOME_DIR" USER="$RUN_USER" LOGNAME="$RUN_USER" \
                  ${telegramBotsExe} --instance agent notify --role vuln-monitor "$msg"; then
                  ${pkgs.util-linux}/bin/logger -t vuln-monitor "telegram-bots notify failed"
                fi
      ''
    else if notifyCfg.enable && notifyCfg.token-file != null then
      pkgs.writeShellScript "vuln-monitor-notify" ''
                set -euo pipefail
                msg=$1
                token_file=${lib.escapeShellArg notifyCfg.token-file}
                if [ ! -r "$token_file" ]; then
                  ${pkgs.util-linux}/bin/logger -t vuln-monitor "notify skipped: token file not readable"
                  exit 0
                fi
                token=$(${pkgs.coreutils}/bin/tr -d '\n' < "$token_file")
                if [ -z "$token" ] || [ "$token" = "REPLACE_ME" ]; then
                  ${pkgs.util-linux}/bin/logger -t vuln-monitor "notify skipped: empty or REPLACE_ME token"
                  exit 0
                fi
                if [ "''${#msg}" -gt 3500 ]; then
                  msg="''${msg:0:3400}

        …truncated…"
                fi
                for chat_id in $(${pkgs.jq}/bin/jq -r '.[]' <<<${lib.escapeShellArg (builtins.toJSON notifyCfg.chat-ids)}); do
                  if ! ${pkgs.curl}/bin/curl -sf --max-time 20 \
                    -X POST "https://api.telegram.org/bot''${token}/sendMessage" \
                    --data-urlencode "chat_id=''${chat_id}" \
                    --data-urlencode "text=''${msg}" \
                    --data-urlencode "disable_web_page_preview=true" \
                    -o /dev/null; then
                    ${pkgs.util-linux}/bin/logger -t vuln-monitor "telegram send failed for chat_id=$chat_id"
                  fi
                done
      ''
    else
      pkgs.writeShellScript "vuln-monitor-notify" ''
        ${pkgs.util-linux}/bin/logger -t vuln-monitor "notify disabled: $1"
      '';


  buttonsOn = notifyCfg.enable && agentTelegramEnabled && notifyCfg.buttons;

  # Alert registry + Telegram buttons + runtime ignore list.
  #   publish          stdin {kind,host,text,items}: store alert, send with buttons
  #   ignore <source>  stdin [{key,reason}]: append to the runtime ignore list
  #   callback         button handler (env TELEGRAM_BOTS_CALLBACK_*): vm:i:<id> / vm:x:<id>
  # Granularity: one button pair per alert (batch); acts on every item in it.
  alertScript = pkgs.writeShellApplication {
    name = "vuln-monitor-alert";
    runtimeInputs = with pkgs; [ coreutils jq util-linux ];
    text = ''
      USER_DIR=${lib.escapeShellArg userDir}
      ALERTS=${lib.escapeShellArg alertsDir}
      IGNORED=${lib.escapeShellArg ignoredFile}
      RUN_USER=${lib.escapeShellArg env.user}
      HOME_DIR=${lib.escapeShellArg env.home}
      ISSUE_REPO=${lib.escapeShellArg notifyCfg.issue-repo}
      BUTTONS=${lib.boolToString buttonsOn}
      GH_TOKEN_FILE=${lib.escapeShellArg (if hasGhToken then config.sops.secrets.main_gh_token.path else "")}
      # Overridable for tests.
      TB=''${VM_TELEGRAM_BOTS:-${telegramBotsExe}}
      GH=''${VM_GH:-${lib.getExe pkgs.gh}}
      NOTIFY=''${VM_NOTIFY:-${notifyScript}}

      log() { logger -t vuln-monitor-alert "$*" 2>/dev/null || echo "$*" >&2; }
      now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

      as_user() {
        if [ "$(id -u)" = 0 ]; then
          runuser -u "$RUN_USER" -- env HOME="$HOME_DIR" USER="$RUN_USER" LOGNAME="$RUN_USER" "$@"
        else
          "$@"
        fi
      }
      own() { if [ "$(id -u)" = 0 ]; then chown "$RUN_USER" "$@"; fi; }
      # Drop inherited STATE_DIRECTORY so the CLI finds the user daemon socket.
      tg_post() { as_user env -u STATE_DIRECTORY "$TB" --instance agent post "$@"; }
      clip() {
        if [ "''${#1}" -gt 3500 ]; then printf '%s\n\n…truncated…' "''${1:0:3400}"; else printf '%s' "$1"; fi
      }
      init_dirs() {
        if [ "$(id -u)" = 0 ]; then
          install -d -o "$RUN_USER" "$USER_DIR" "$ALERTS"
        else
          mkdir -p "$ALERTS"
        fi
      }

      ignore_add() {
        local src=$1 new
        new=$(cat)
        init_dirs
        exec 8>"$USER_DIR/.ignored.lock"
        flock 8
        if [ ! -s "$IGNORED" ]; then echo '[]' >"$IGNORED"; fi
        # Only well-formed string keys are persisted; file goes via --slurpfile (no ARG_MAX).
        jq -c --slurpfile cur "$IGNORED" --arg src "$src" --arg at "$(now)" '
          ($cur[0] | map(.key)) as $have
          | $cur[0] + [ .[] | select((.key | type) == "string" and (.key | length) <= 300)
                     | select(.key as $k | $have | index($k) | not)
                     | {key, reason: ((.reason // "") | tostring | .[:300]), source: $src, at: $at} ]
        ' <<<"$new" >"$IGNORED.tmp"
        mv "$IGNORED.tmp" "$IGNORED"
        chmod 0600 "$IGNORED"
        own "$IGNORED" "$USER_DIR/.ignored.lock"
        exec 8>&-
      }

      publish() {
        local payload text id file mid
        payload=$(cat)
        text=$(clip "$(jq -r '.text' <<<"$payload")")
        if [ "$BUTTONS" != true ]; then
          "$NOTIFY" "$text"
          return 0
        fi
        init_dirs
        id=$(date +%s%N | sha256sum | cut -c1-12)
        file="$ALERTS/$id.json"
        jq -c --arg id "$id" --arg at "$(now)" --arg text "$text" \
          '. + {id: $id, created: $at, state: "open", text: $text}' <<<"$payload" >"$file.tmp"
        mv "$file.tmp" "$file"
        chmod 0600 "$file"
        own "$file"
        if mid=$(tg_post --button "Create GH Issue=vm:i:$id" --button "Ignore=vm:x:$id" "$text"); then
          jq -c --arg m "$mid" '. + {message_id: $m}' "$file" >"$file.tmp" && mv "$file.tmp" "$file"
          own "$file"
          log "alert $id sent (message $mid)"
        else
          log "alert $id: button post failed; falling back to plain notify"
          "$NOTIFY" "$text"
        fi
      }

      # Edit the alert message to show the outcome (also removes the buttons).
      settle() {
        local file=$1 outcome=$2 msg=$3 text
        text=$(jq -r '.text' "$file")
        if [ -n "$msg" ]; then
          tg_post --edit-message-id "$msg" "$text"$'\n\n'"$outcome" >/dev/null || log "edit of message $msg failed"
        fi
      }

      outcome_of() {
        case "$(jq -r '.state' "$1")" in
          issue) printf '✅ GH issue: %s' "$(jq -r '.issue_url' "$1")" ;;
          ignored) printf '🙈 Ignored (%s item(s)); will not re-alert' "$(jq '.items | length' "$1")" ;;
        esac
      }

      issue_title() {
        jq -r '
          if (.items | length) == 1 then
            .items[0] as $i
            | "vuln: \($i.cve // $i.title // $i.key) in \($i.pname // $i.source // "feed")"
              + (if $i.score then " (CVSS \($i.score))" else "" end)
          else
            "vuln: \(.items | length) findings on \(.host) (\(.created[:10]))"
          end' "$1"
      }

      issue_body() {
        jq -r '
          "<!-- vuln-monitor-alert:\(.id) -->",
          "Raised by vuln-monitor on `\(.host)` at \(.created).",
          "",
          (if .summary then "**Triage:** \(.summary)\n" else empty end),
          (if .nixpkgs then "**nixpkgs pin:** \(.nixpkgs)\n" else empty end),
          (if .hosts then "**Affected hosts:** \(.hosts)\n" else empty end),
          "## Findings",
          (.items[] |
            if .cve then
              "- [\(.cve)](https://nvd.nist.gov/vuln/detail/\(.cve)) `\(.name // .pname)` CVSS \(.score // "n/a")"
              + (if .note then " - \(.note)" else "" end)
            else
              "- [\(.title // .key)](\(.link // "")) (\(.source // "feed"))"
            end)' "$1"
      }

      callback() {
        local data=''${TELEGRAM_BOTS_CALLBACK_DATA:-} msg=''${TELEGRAM_BOTS_CALLBACK_MESSAGE_ID:-}
        local re='^vm:([ix]):([0-9a-f]{12})$' action id file url
        if ! [[ $data =~ $re ]]; then
          log "ignoring callback data: $data"
          return 0
        fi
        action=''${BASH_REMATCH[1]}
        id=''${BASH_REMATCH[2]}
        file="$ALERTS/$id.json"
        if [ ! -f "$file" ]; then
          if [ -n "$msg" ]; then tg_post --edit-message-id "$msg" "⚠️ Alert $id no longer on record." >/dev/null || true; fi
          return 0
        fi
        exec 9>"$ALERTS/$id.lock"
        flock 9
        # Idempotent: a second press (or a double-delivered callback) just re-shows the outcome.
        if [ "$(jq -r '.state' "$file")" != open ]; then
          log "alert $id already $(jq -r '.state' "$file"); no-op"
          settle "$file" "$(outcome_of "$file")" "$msg"
          return 0
        fi
        case "$action" in
          i)
            local token=""
            if [ -n "$GH_TOKEN_FILE" ] && [ -r "$GH_TOKEN_FILE" ]; then token=$(tr -d '\n' <"$GH_TOKEN_FILE"); fi
            export GH_TOKEN=''${token:-''${GH_TOKEN:-}}
            # A crash after create but before state write must not create a duplicate.
            url=$("$GH" issue list --repo "$ISSUE_REPO" --state all \
              --search "vuln-monitor-alert:$id in:body" --json url --jq '.[0].url // empty' 2>/dev/null || true)
            if [ -z "$url" ]; then
              url=$(issue_body "$file" | "$GH" issue create --repo "$ISSUE_REPO" \
                --title "$(issue_title "$file")" --body-file -)
            fi
            jq -c --arg u "$url" --arg at "$(now)" '. + {state: "issue", issue_url: $u, done_at: $at}' "$file" >"$file.tmp"
            mv "$file.tmp" "$file"
            own "$file"
            log "alert $id -> issue $url"
            ;;
          x)
            jq -c '[.items[] | {key, reason: "ignored via Telegram button"}]' "$file" | ignore_add telegram-button
            jq -c --arg at "$(now)" '. + {state: "ignored", done_at: $at}' "$file" >"$file.tmp"
            mv "$file.tmp" "$file"
            own "$file"
            log "alert $id -> ignored"
            ;;
        esac
        settle "$file" "$(outcome_of "$file")" "$msg"
      }

      cmd=''${1:-}
      shift || true
      case "$cmd" in
        publish) publish ;;
        ignore) ignore_add "''${1:-manual}" ;;
        callback) callback ;;
        *) echo "usage: vuln-monitor-alert publish|ignore <source>|callback" >&2; exit 2 ;;
      esac
    '';
  };

  callbackPackage = pkgs.writeShellScriptBin "vuln-monitor-callback" ''
    exec ${lib.getExe alertScript} callback
  '';

  # Prepare isolated worktree, prefilter by host closure + NVD ranges, run
  # grok as env.user, gate Telegram.
  # Args: <kind> <inbox.json> <raw_telegram_body>
  triageScript = pkgs.writeShellApplication {
    name = "vuln-monitor-triage";
    runtimeInputs = with pkgs; [
      coreutils
      git
      gh
      hostname
      jq
      nix
      python3
      util-linux
    ];
    text = ''
      set -euo pipefail

      log() { logger -t vuln-monitor-triage "$*"; }

      KIND=$1
      INBOX=$2
      RAW_BODY=$3

      HOST=$(hostname -s)
      REPO=${lib.escapeShellArg dotfilesDir}
      WORKTREE=${lib.escapeShellArg worktreeDir}
      SKILL_DIR=${lib.escapeShellArg triageSkill}
      GROK=${lib.escapeShellArg grokExe}
      TIMEOUT_SEC=${lib.escapeShellArg (toString triageCfg.timeout-sec)}
      PREFILTER_ON=${lib.boolToString triageCfg.prefilter.enable}
      PREFILTER_TIMEOUT=${lib.escapeShellArg (toString triageCfg.prefilter.timeout-sec)}
      PREFILTER_PY=${./vuln-monitor-triage/prefilter.py}
      PREFILTER_CACHE=${lib.escapeShellArg prefilterCacheDir}
      ALERT=${lib.getExe alertScript}
      RUN_USER=${lib.escapeShellArg env.user}
      HOME_DIR=${lib.escapeShellArg env.home}
      GH_TOKEN_FILE=${lib.escapeShellArg (
        if hasGhToken then config.sops.secrets.main_gh_token.path else ""
      )}

      # Send an alert (with Create GH Issue / Ignore buttons when enabled).
      # Args: <text> [items-json]
      publish() {
        jq -n --arg kind "$KIND" --arg host "$HOST" --arg text "$1" --argjson items "''${2:-[]}" \
          --arg summary "''${3:-}" --arg nixpkgs "''${4:-}" --arg hosts "''${5:-}" \
          '{kind:$kind,host:$host,text:$text,items:$items,summary:$summary,nixpkgs:$nixpkgs,hosts:$hosts}
           | with_entries(select(.value != ""))' \
          | "$ALERT" publish
      }
      raw_items() { jq -c '.items' "$INBOX"; }

      if [ ! -f "$INBOX" ]; then
        log "inbox missing: $INBOX"
        ${notifyScript} "⚠️ vuln-monitor-triage ($HOST): inbox missing; raw findings:"$'\n\n'"$RAW_BODY"
        exit 0
      fi

      item_count=$(jq '.items | length' "$INBOX")
      stamp=$(date -u +%Y%m%dT%H%M%SZ)
      short=$(jq -r '.items[0].key // "item"' "$INBOX" | tr -c 'a-zA-Z0-9._-' '_' | cut -c1-40)
      # Suggested name for easy_fix PRs only; triage itself stays on detached HEAD.
      branch="vuln-monitor/''${stamp}-''${short}"

      # All git ops as RUN_USER so the interactive repo's .git stays user-owned.
      as_user() {
        runuser -u "$RUN_USER" -- env HOME="$HOME_DIR" USER="$RUN_USER" LOGNAME="$RUN_USER" "$@"
      }

      # Drop leftover local vuln-monitor/* refs from older runs (remote PR branches stay).
      prune_stale_vuln_branches() {
        local b
        while IFS= read -r b; do
          [ -n "$b" ] || continue
          as_user git -C "$REPO" branch -D "$b" >/dev/null 2>&1 || true
        done < <(as_user git -C "$REPO" branch --list 'vuln-monitor/*' --format='%(refname:short)' 2>/dev/null || true)
      }

      prepare_worktree() {
        as_user mkdir -p "$(dirname "$WORKTREE")"
        if [ ! -d "$REPO/.git" ] && [ ! -f "$REPO/.git" ]; then
          log "repo missing or not a git checkout: $REPO"
          return 1
        fi
        as_user git -C "$REPO" worktree prune >/dev/null 2>&1 || true
        if [ -d "$WORKTREE" ]; then
          if ! as_user git -C "$WORKTREE" fetch origin main >/dev/null 2>&1; then
            log "git fetch failed in worktree"
            return 1
          fi
          # Detached at origin/main — no named branch unless the agent creates one for a PR.
          if ! as_user git -C "$WORKTREE" checkout --detach origin/main >/dev/null 2>&1 \
            || ! as_user git -C "$WORKTREE" reset --hard origin/main >/dev/null 2>&1 \
            || ! as_user git -C "$WORKTREE" clean -fd >/dev/null 2>&1; then
            log "git reset failed; recreating worktree"
            as_user git -C "$REPO" worktree remove --force "$WORKTREE" >/dev/null 2>&1 \
              || as_user rm -rf "$WORKTREE"
          fi
        fi
        if [ ! -d "$WORKTREE" ]; then
          if ! as_user git -C "$REPO" fetch origin main >/dev/null 2>&1; then
            log "git fetch failed in repo"
            return 1
          fi
          if ! as_user git -C "$REPO" worktree add --detach "$WORKTREE" origin/main >/dev/null 2>&1; then
            log "git worktree add failed"
            return 1
          fi
        fi
        prune_stale_vuln_branches
        return 0
      }

      if ! prepare_worktree; then
        log "worktree prepare failed; notifying raw findings"
        publish "⚠️ vuln-monitor ($HOST): triage worktree failed ($item_count item(s))"$'\n\n'"$RAW_BODY" "$(raw_items)"
        exit 0
      fi

      # nixpkgs pin the hosts are built from (tack lock in the worktree).
      PIN_LINE=$(jq -r '.nixpkgs | "\(.lastModified | todate | .[:10]) (\(.rev[:7]))"' "$WORKTREE/.tack/pins.lock.json" 2>/dev/null || true)

      # Prefilter (vulnix only): drop findings in no host closure / outside every NVD range.
      SUPPRESSED=0
      SUPPRESS_NOTE=""
      UNCHECKED=""
      if [ "$KIND" = vulnix ] && [ "$PREFILTER_ON" = true ]; then
        as_user mkdir -p "$PREFILTER_CACHE"
        pre="$PREFILTER_CACHE/prefilter-$stamp.json"
        chmod a+rX "$INBOX" "$(dirname "$INBOX")" 2>/dev/null || true
        if timeout --signal=KILL "$PREFILTER_TIMEOUT" \
          runuser -u "$RUN_USER" -- env HOME="$HOME_DIR" USER="$RUN_USER" LOGNAME="$RUN_USER" \
          python3 "$PREFILTER_PY" "$INBOX" "$WORKTREE" "$PREFILTER_CACHE" "$pre" 2>"$PREFILTER_CACHE/prefilter.err"; then
          suppressed=$(jq -c '[.items[] | select(.status == "suppress") | {key, reason}]' "$pre")
          SUPPRESSED=$(jq 'length' <<<"$suppressed")
          if [ "$SUPPRESSED" -gt 0 ]; then
            "$ALERT" ignore triage-prefilter <<<"$suppressed"
            SUPPRESS_NOTE=$(jq -r '[.[].reason | sub(" \\(.*$"; "") | sub("^[^ ]+ is "; "")] | group_by(.) | map("\(length)x \(.[0])") | join("; ")' <<<"$suppressed")
          fi
          UNCHECKED=$(jq -r '.hosts_unchecked | join(", ")' "$pre")
          enriched="''${INBOX%.json}.enriched.json"
          jq -c --slurpfile pre "$pre" '
            .items |= [ .[] | . as $i
              | ($pre[0].items[] | select(.key == $i.key)) as $p
              | select($p.status == "candidate") | . + {prefilter: $p} ]
            | . + {nixpkgs: $pre[0].nixpkgs, hosts_checked: $pre[0].hosts_checked,
                   hosts_unchecked: $pre[0].hosts_unchecked, closure_note: $pre[0].closure_note}
          ' "$INBOX" >"$enriched"
          chmod a+r "$enriched"
          INBOX=$enriched
          item_count=$(jq '.items | length' "$INBOX")
          log "prefilter: suppressed=$SUPPRESSED candidates=$item_count"
          if [ "$item_count" -eq 0 ]; then
            log "all findings suppressed by prefilter: $SUPPRESS_NOTE"
            exit 0
          fi
        else
          log "prefilter failed: $(head -c 400 "$PREFILTER_CACHE/prefilter.err" 2>/dev/null || true); continuing with raw items"
        fi
      fi

      out=$(mktemp)
      err=$(mktemp)
      trap 'rm -f "$out" "$err"' EXIT

      gh_token=""
      if [ -n "$GH_TOKEN_FILE" ] && [ -r "$GH_TOKEN_FILE" ]; then
        gh_token=$(tr -d '\n' < "$GH_TOKEN_FILE")
      fi

      # Inbox lives under StateDirectory (root); make it readable to the agent user.
      chmod a+rX "$INBOX" "$(dirname "$INBOX")" 2>/dev/null || true

      # Exit 77 tells the scan/feeds caller to fail after it has saved state.
      if ! login_err=$(as_user ${config.my.programs.grok.requireLogin} 2>&1); then
        log "$login_err"
        publish "⚠️ vuln-monitor ($HOST): triage skipped, run \`grok login\`; $item_count raw item(s)"$'\n\n'"$RAW_BODY" "$(raw_items)"
        exit 77
      fi

      # Run agent as the interactive user so grok login, gh, and git creds work.
      set +e
      timeout --signal=KILL "$TIMEOUT_SEC" \
        runuser -u "$RUN_USER" -- \
        env HOME="$HOME_DIR" USER="$RUN_USER" LOGNAME="$RUN_USER" \
          VULN_INBOX="$INBOX" VULN_KIND="$KIND" VULN_HOST="$HOST" \
          VULN_WORKTREE="$WORKTREE" VULN_REPO="$REPO" VULN_BRANCH="$branch" \
          VULN_SKILL="$SKILL_DIR" VULN_NIXPKGS="$PIN_LINE" \
          GH_TOKEN="$gh_token" GH_HOST=github.com \
        "$GROK" --trust --always-approve --cwd "$WORKTREE" \
        --background-wait-timeout "$((TIMEOUT_SEC / 2))" \
          -p "Read \$VULN_SKILL/SKILL.md and follow that skill exactly (not a global ~/.claude skill). Inbox: $INBOX. Kind: $KIND. Host: $HOST. Worktree at $WORKTREE is detached on origin/main; create branch \$VULN_BRANCH only for easy_fix PRs. Never modify $REPO." \
        >"$out" 2>"$err"
      agent_rc=$?
      set -e

      if [ "$agent_rc" -ne 0 ]; then
        err_head=$(head -c 800 "$err" || true)
        log "grok failed rc=$agent_rc: $err_head"
        publish "⚠️ vuln-monitor ($HOST): triage failed (rc=$agent_rc); $item_count raw item(s)"$'\n\n'"$RAW_BODY" "$(raw_items)"
        exit 0
      fi

      # Last line that looks like a JSON object (skill requires final-line JSON).
      verdict_json=$(${pkgs.gnugrep}/bin/grep -E '^[[:space:]]*\{' "$out" | tail -n1 || true)

      if [ -z "$verdict_json" ] || ! jq -e '.verdict' >/dev/null 2>&1 <<<"$verdict_json"; then
        log "failed to parse verdict JSON from agent stdout"
        publish "⚠️ vuln-monitor ($HOST): triage produced no verdict; $item_count raw item(s)"$'\n\n'"$RAW_BODY" "$(raw_items)"
        exit 0
      fi

      verdict=$(jq -r '.verdict' <<<"$verdict_json")
      summary=$(jq -r '.summary // empty' <<<"$verdict_json")
      pr_url=$(jq -r '.pr_url // empty' <<<"$verdict_json")
      log "verdict=$verdict pr_url=''${pr_url:-none} summary=$(printf '%s' "$summary" | head -c 200)"

      # Agent output is advisory: auto-ignore only items it explicitly marks
      # status == "not_affected" (and that exist in the inbox). Missing or invalid
      # status, or a top-level verdict alone, never ignores anything.
      agent_items=$(jq -c '[.items // [] | .[] | select(.key)]' <<<"$verdict_json")
      not_aff=$(jq -c --slurpfile inbox "$INBOX" '
        ($inbox[0].items | map(.key)) as $valid
        | [ .[] | select(.status == "not_affected" and (.key as $k | $valid | index($k)))
            | {key, reason: ("agent: " + ((.reason // "") | tostring | .[:200]))} ]
      ' <<<"$agent_items")
      if [ "$(jq 'length' <<<"$not_aff")" -gt 0 ] && [ "$KIND" = vulnix ]; then
        "$ALERT" ignore triage-agent <<<"$not_aff"
      fi
      # Feeds suppression is not persisted (feeds-seen dedupes), so the verdict may suppress.
      if [ "$KIND" = feeds ] && [ "$verdict" = not_affected ]; then
        not_aff=$(jq -c '[.items[] | {key, reason: "feeds verdict"}]' "$INBOX")
      fi
      SUPPRESSED=$((SUPPRESSED + $(jq 'length' <<<"$not_aff")))

      alert_items=$(jq -c --argjson na "$not_aff" --argjson av "$agent_items" '
        [ .items[] | . as $i
          | select(($na | map(.key) | index($i.key)) | not)
          | . + {note: (($av[] | select(.key == $i.key) | .reason) // null)}
          | if .note == null then del(.note) else . end ]
      ' "$INBOX")

      if [ "$(jq 'length' <<<"$alert_items")" -eq 0 ]; then
        log "suppressing Telegram: $summary"
        exit 0
      fi
      # Items remain unconfirmed: a bare not_affected verdict must not hide them.
      if [ "$verdict" = not_affected ]; then
        verdict=needs_review
        summary="Agent verdict not_affected but not every item was explicitly marked: $summary"
      fi

      hosts=$(jq -r --argjson av "$agent_items" '
        [ .[] | . as $i | (($av[] | select(.key == $i.key) | .hosts) // $i.prefilter.hosts // [])[] ]
        | unique | join(", ")' <<<"$alert_items")
      body=$(jq -r '
        .[:15][]
        | if .cve then "• \(.score) \(.cve) — \(.name)\n  https://nvd.nist.gov/vuln/detail/\(.cve)"
          else "• [\(.source)] \(.title)\n  \(.link)" end
      ' <<<"$alert_items")
      extra=""
      n_alert=$(jq 'length' <<<"$alert_items")
      if [ "$n_alert" -gt 15 ]; then extra=$(printf '\n…and %s more' "$((n_alert - 15))"); fi

      facts=""
      if [ "$KIND" = vulnix ]; then
        if [ -n "$hosts" ]; then facts="Affected hosts: $hosts"$'\n'; fi
        if [ -n "$PIN_LINE" ]; then facts="''${facts}nixpkgs pin: $PIN_LINE"$'\n'; fi
        if [ "$SUPPRESSED" -gt 0 ]; then facts="''${facts}Auto-ignored: $SUPPRESSED (''${SUPPRESS_NOTE:-see triage notes})"$'\n'; fi
        if [ -n "$UNCHECKED" ]; then facts="''${facts}Not evaluated: $UNCHECKED"$'\n'; fi
      fi

      case "$verdict" in
        not_affected)
          log "suppressing Telegram: $summary"
          ;;
        easy_fix)
          pr_line=""
          if [ -z "$pr_url" ] || [ "$pr_url" = "null" ]; then
            head="🔐 vuln-monitor ($HOST): easy_fix without pr_url — needs review"
          else
            head="🔧 vuln-monitor ($HOST): easy_fix PR opened"
            pr_line="$pr_url"$'\n'
          fi
          publish "$head"$'\n\n'"$summary"$'\n\n'"$facts$pr_line"$'\n'"$body$extra" "$alert_items" "$summary" "$PIN_LINE" "$hosts"
          ;;
        needs_review)
          publish "🔐 vuln-monitor ($HOST): needs review"$'\n\n'"$summary"$'\n\n'"$facts"$'\n'"$body$extra" "$alert_items" "$summary" "$PIN_LINE" "$hosts"
          ;;
        *)
          log "unknown verdict=$verdict"
          publish "⚠️ vuln-monitor ($HOST): unknown verdict '$verdict'"$'\n\n'"$summary"$'\n\n'"$facts"$'\n'"$body$extra" "$alert_items" "$summary" "$PIN_LINE" "$hosts"
          ;;
      esac
    '';
  };

  scanScript = pkgs.writeShellApplication {
    name = "vuln-monitor-scan";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      hostname
      jq
      util-linux
      vulnix
    ];
    text = ''
            set -euo pipefail

            log() { logger -t vuln-monitor "$*"; }

            STATE_DIR=${lib.escapeShellArg stateDir}
            SEEN_FILE=${lib.escapeShellArg seenFile}
            ERROR_FLAG=${lib.escapeShellArg errorFlag}
            INBOX_DIR=${lib.escapeShellArg triageInboxDir}
            MIN_CVSS=${lib.escapeShellArg (toString severityFloor)}
            WHITELIST=${lib.escapeShellArg whitelistToml}
            IGNORED=${lib.escapeShellArg ignoredFile}
            CACHE_DIR="''${STATE_DIR}/vulnix-cache"
            HOST=$(hostname -s)
            TRIAGE=${lib.boolToString triageCfg.enable}
            login_missing=""

            mkdir -p "$STATE_DIR" "$CACHE_DIR" "$INBOX_DIR"
            cd "$STATE_DIR"

            baseline=0
            if [ ! -f "$SEEN_FILE" ]; then
              baseline=1
            fi

            tmp=$(mktemp)
            trap 'rm -f "$tmp"' EXIT

            log "starting vulnix --system (min CVSS $MIN_CVSS)"
            # vulnix exits 2 when any non-whitelisted CVE is present — that is
            # success with findings, not a scanner failure (stderr stays empty).
            set +e
            HOME="$STATE_DIR" vulnix --system --json \
              --cache-dir "$CACHE_DIR" \
              -w "$WHITELIST" \
              >"$tmp" 2>vulnix.err
            vulnix_rc=$?
            set -e
            if [ "$vulnix_rc" -ne 0 ] && [ "$vulnix_rc" -ne 2 ]; then
              err=$(head -c 500 vulnix.err || true)
              log "vulnix failed rc=$vulnix_rc: $err"
              if ${lib.boolToString cfg.notify-on-error}; then
                if [ ! -f "$ERROR_FLAG" ]; then
                  ${notifyScript} "⚠️ vuln-monitor ($HOST): vulnix scan failed (rc=$vulnix_rc)
      $err"
                  touch "$ERROR_FLAG"
                fi
              fi
              exit 0
            fi
            if ! jq -e 'type == "array"' "$tmp" >/dev/null 2>&1; then
              err=$(head -c 500 vulnix.err || true)
              log "vulnix produced non-JSON output rc=$vulnix_rc: $err"
              if ${lib.boolToString cfg.notify-on-error}; then
                if [ ! -f "$ERROR_FLAG" ]; then
                  ${notifyScript} "⚠️ vuln-monitor ($HOST): vulnix scan failed (bad JSON, rc=$vulnix_rc)
      $err"
                  touch "$ERROR_FLAG"
                fi
              fi
              exit 0
            fi
            rm -f "$ERROR_FLAG"

            findings=$(jq -c --argjson min "$MIN_CVSS" '
              [
                .[] as $pkg
                | ($pkg.affected_by // [])[] as $cve
                | ($pkg.cvssv3_basescore[$cve] // 0) as $score
                | select(($score | tonumber) >= $min)
                | {
                    key: ($pkg.pname + ":" + $cve),
                    pname: $pkg.pname,
                    name: $pkg.name,
                    cve: $cve,
                    score: $score
                  }
              ] | unique_by(.key) | sort_by(-.score, .key)
            ' "$tmp")

            # Runtime ignore list (Telegram Ignore button, triage auto-ignores).
            if [ -s "$IGNORED" ]; then
              findings=$(jq -c --slurpfile ign "$IGNORED" '
                ([$ign[0][].key]) as $k | [ .[] | select(.key as $x | $k | index($x) | not) ]
              ' <<<"$findings")
            fi

            total=$(jq 'length' <<<"$findings")
            if [ "$baseline" -eq 1 ]; then
              jq -c '[.[].key] | unique | sort' <<<"$findings" >"$SEEN_FILE.tmp"
              mv "$SEEN_FILE.tmp" "$SEEN_FILE"
              log "baselined $total finding(s); no notify on first run"
              exit 0
            fi

            seen=$(cat "$SEEN_FILE")
            new=$(jq -c --argjson seen "$seen" '
              [ .[] | select(.key as $k | ($seen | index($k) | not)) ]
            ' <<<"$findings")

            new_count=$(jq 'length' <<<"$new")
            log "findings at/above floor: $total; new: $new_count"

            if [ "$new_count" -gt 0 ]; then
              body=$(jq -r '
                .[:15][]
                | "• \(.score) \(.cve) — \(.name)\n  https://nvd.nist.gov/vuln/detail/\(.cve)"
              ' <<<"$new")
              extra=""
              if [ "$new_count" -gt 15 ]; then
                extra=$(printf '\n…and %s more' "$((new_count - 15))")
              fi
              raw="🔐 vuln-monitor ($HOST): $new_count new ≥$MIN_CVSS finding(s)

      $body$extra"

              if [ "$TRIAGE" = "true" ]; then
                inbox="$INBOX_DIR/vulnix-$(date -u +%Y%m%dT%H%M%SZ).json"
                jq -c --arg host "$HOST" '{kind:"vulnix",host:$host,items:.}' <<<"$new" >"$inbox"
                rc=0
                ${lib.getExe triageScript} vulnix "$inbox" "$raw" || rc=$?
                case $rc in
                  0) ;;
                  77) login_missing=1 ;;
                  *) exit "$rc" ;;
                esac
              else
                jq -n --arg host "$HOST" --arg text "$raw" --argjson items "$new" \
                  '{kind:"vulnix",host:$host,text:$text,items:$items}' \
                  | ${lib.getExe alertScript} publish
                log "notified $new_count new finding(s)"
              fi
            fi

            jq -c --argjson seen "$seen" '
              (($seen + [.[].key]) | unique | sort)
            ' <<<"$findings" >"$SEEN_FILE.tmp"
            mv "$SEEN_FILE.tmp" "$SEEN_FILE"

            if [ -n "$login_missing" ]; then
              echo "vuln-monitor: grok is not signed in; run \`grok login\`. Raw findings were sent without triage." >&2
              exit 1
            fi
    '';
  };

  feedsPy = pkgs.writeText "vuln-monitor-feeds.py" ''
    import json, sys, urllib.request, xml.etree.ElementTree as ET

    sources_path, keywords_path, seen_path = sys.argv[1:4]
    with open(sources_path) as f:
        sources = json.load(f)
    with open(keywords_path) as f:
        keywords = [k.lower() for k in json.load(f)]
    with open(seen_path) as f:
        seen = set(json.load(f))

    def text_of(el):
        if el is None:
            return ""
        return "".join(el.itertext()).strip()

    def local(tag):
        return tag.rsplit("}", 1)[-1]

    hits = []
    errors = []
    for src in sources:
        name, url = src["name"], src["url"]
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "vuln-monitor-feeds/1.0"})
            with urllib.request.urlopen(req, timeout=30) as resp:
                raw = resp.read()
            root = ET.fromstring(raw)
        except Exception as e:
            errors.append(f"{name}: {e}")
            continue

        entries = []
        for item in root.iter():
            if local(item.tag) != "item":
                continue
            title = link = summary = guid = ""
            for child in list(item):
                t = local(child.tag)
                if t == "title":
                    title = text_of(child)
                elif t == "link":
                    link = text_of(child) or child.attrib.get("href", "")
                elif t in ("description", "summary"):
                    summary = text_of(child)
                elif t == "guid":
                    guid = text_of(child)
            entries.append((title, link, summary, guid or link or title))
        if not entries:
            for item in root.iter():
                if local(item.tag) != "entry":
                    continue
                title = link = summary = guid = ""
                for child in list(item):
                    t = local(child.tag)
                    if t == "title":
                        title = text_of(child)
                    elif t == "link":
                        link = child.attrib.get("href", "") or text_of(child)
                    elif t in ("summary", "content"):
                        summary = text_of(child)
                    elif t == "id":
                        guid = text_of(child)
                entries.append((title, link, summary, guid or link or title))

        for title, link, summary, guid in entries[:40]:
            blob = f"{title}\n{summary}".lower()
            if keywords and not any(k in blob for k in keywords):
                continue
            key = f"{name}:{guid}"
            if key in seen:
                continue
            hits.append({
                "key": key,
                "source": name,
                "title": title[:200],
                "link": link,
            })

    print(json.dumps({"hits": hits, "errors": errors}))
  '';

  feedsScript = pkgs.writeShellApplication {
    name = "vuln-monitor-feeds";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      hostname
      jq
      util-linux
      python3
    ];
    text = ''
            set -euo pipefail

            log() { logger -t vuln-monitor-feeds "$*"; }

            STATE_DIR=${lib.escapeShellArg stateDir}
            SEEN_FILE=${lib.escapeShellArg feedsSeenFile}
            ERROR_FLAG=${lib.escapeShellArg feedsErrorFlag}
            INBOX_DIR=${lib.escapeShellArg triageInboxDir}
            HOST=$(hostname -s)
            TRIAGE=${lib.boolToString triageCfg.enable}
            login_missing=""

            mkdir -p "$STATE_DIR" "$INBOX_DIR"
            baseline=0
            seen_input=$SEEN_FILE
            if [ ! -f "$SEEN_FILE" ]; then
              baseline=1
              seen_input=$(mktemp)
              echo '[]' > "$seen_input"
              trap 'rm -f "$seen_input"' EXIT
            fi

            result=$(python3 ${feedsPy} ${sourcesJsonFile} ${keywordsJsonFile} "$seen_input")

            err_count=$(jq '.errors | length' <<<"$result")
            if [ "$err_count" -gt 0 ]; then
              errs=$(jq -r '.errors[]' <<<"$result")
              log "feed fetch errors: $errs"
              if ${lib.boolToString cfg.notify-on-error}; then
                if [ ! -f "$ERROR_FLAG" ]; then
                  ${notifyScript} "⚠️ vuln-monitor-feeds ($HOST): feed errors
      $errs"
                  touch "$ERROR_FLAG"
                fi
              fi
            else
              rm -f "$ERROR_FLAG"
            fi

            new_count=$(jq '.hits | length' <<<"$result")
            log "new filtered feed hits: $new_count"

            if [ "$baseline" -eq 1 ]; then
              jq -c '[.hits[].key] | unique | sort' <<<"$result" >"$SEEN_FILE.tmp"
              mv "$SEEN_FILE.tmp" "$SEEN_FILE"
              log "baselined $new_count feed hit(s); no notify on first run"
              exit 0
            fi

            if [ "$new_count" -gt 0 ]; then
              body=$(jq -r '
                .hits[:10][]
                | "• [\(.source)] \(.title)\n  \(.link)"
              ' <<<"$result")
              extra=""
              if [ "$new_count" -gt 10 ]; then
                extra=$(printf '\n…and %s more' "$((new_count - 10))")
              fi
              raw="📰 vuln-monitor-feeds ($HOST): $new_count new item(s)

      $body$extra"

              if [ "$TRIAGE" = "true" ]; then
                inbox="$INBOX_DIR/feeds-$(date -u +%Y%m%dT%H%M%SZ).json"
                jq -c --arg host "$HOST" '{kind:"feeds",host:$host,items:.hits}' <<<"$result" >"$inbox"
                rc=0
                ${lib.getExe triageScript} feeds "$inbox" "$raw" || rc=$?
                case $rc in
                  0) ;;
                  77) login_missing=1 ;;
                  *) exit "$rc" ;;
                esac
              else
                jq -c --arg host "$HOST" --arg text "$raw" \
                  '{kind:"feeds",host:$host,text:$text,items:.hits}' <<<"$result" \
                  | ${lib.getExe alertScript} publish
              fi

              seen=$(cat "$SEEN_FILE")
              jq -c --argjson seen "$seen" '
                (($seen + [.hits[].key]) | unique | sort)
              ' <<<"$result" >"$SEEN_FILE.tmp"
              mv "$SEEN_FILE.tmp" "$SEEN_FILE"
            fi

            if [ -n "$login_missing" ]; then
              echo "vuln-monitor: grok is not signed in; run \`grok login\`. Raw findings were sent without triage." >&2
              exit 1
            fi
    '';
  };
in
{
  options.my.services.vuln-monitor = {
    enable = lib.mkEnableOption ''
      Periodic vulnix --system scan with Telegram notify on new findings at/above
      the severity floor. Optional human-signal RSS/Atom feeds share the same
      notify path. Disabled by default.
    '';

    schedule = lib.mkOption {
      type = lib.types.str;
      default = "Sun *-*-* 04:30:00";
      description = ''
        systemd `OnCalendar` expression for the vulnix scan timer.
        Default: weekly Sunday 04:30 local time.
      '';
    };

    min-severity = lib.mkOption {
      type = lib.types.enum [
        "critical"
        "high"
        "medium"
        "low"
      ];
      default = "high";
      description = ''
        Minimum CVSSv3 severity to notify on.
        critical≥9.0, high≥7.0, medium≥4.0, low≥0.1.
        CVEs without a CVSSv3 score are treated as 0 and ignored.
      '';
    };

    ignore-cves = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "CVE-2023-12345" ];
      description = "CVE ids whitelisted for every package (vulnix `[\"*\"]` rule).";
    };

    ignore-packages = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "audiofile" ];
      description = "Package names (pname) whose advisories are fully whitelisted.";
    };

    extra-whitelist = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Raw TOML appended to the generated vulnix whitelist.";
    };

    notify-on-error = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        On scanner/network failure, send one Telegram notice and stay quiet until
        the next successful run (flag cleared on success).
      '';
    };

    triage = {
      enable = lib.mkEnableOption ''
        Run grok on new findings before Telegram. Suppresses not_affected
        alerts; opens a PR for easy_fix; otherwise sends a needs_review verdict.
      '';

      timeout-sec = lib.mkOption {
        type = lib.types.ints.positive;
        default = 600;
        description = "Hard kill timeout (seconds) for the grok triage process.";
      };

      prefilter = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Before the agent runs, evaluate every flake host's derivation closure
            (no builds) and check NVD version ranges. Findings in no host
            closure, or outside every affected range, are auto-ignored with a reason.
          '';
        };

        timeout-sec = lib.mkOption {
          type = lib.types.ints.positive;
          default = 1800;
          description = "Kill timeout (seconds) for the prefilter (host evals + NVD lookups).";
        };
      };

      repo = lib.mkOption {
        type = lib.types.str;
        default = "${env.home}/repos/personal/dotfiles";
        description = "Interactive git checkout (read-only reference; never modified by triage).";
      };

      worktree = lib.mkOption {
        type = lib.types.str;
        default = "${env.home}/.local/share/vuln-monitor/git-worktree";
        description = "Isolated git worktree used for easy_fix commits and PRs.";
      };
    };

    notify.telegram = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Send alerts via telegram-bots instance agent (preferred) or a legacy
          curl path when `token-file` is set and the agent bridge is disabled.
        '';
      };

      chat-ids = lib.mkOption {
        type = lib.types.listOf lib.types.int;
        default = [ ];
        example = [ 8348310754 ];
        description = ''
          Legacy curl notify only. Prefer telegram-bots.instances.agent.chat-ids when the
          agent bridge is enabled.
        '';
      };

      buttons = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Attach "Create GH Issue" / "Ignore" buttons to every alert (one pair per
          alert batch). Needs telegram-bots.instances.agent; installs its
          callbackCommand.
        '';
      };

      issue-repo = lib.mkOption {
        type = lib.types.str;
        default = "danieloakman/dotfiles";
        description = "GitHub repo (owner/name) the Create GH Issue button files into.";
      };

      token-file = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Legacy Bot API token file for curl notify when telegram-bots agent is
          disabled. Unused when the agent bridge is enabled.
        '';
      };
    };

    feeds = {
      enable = lib.mkEnableOption ''
        Poll allowlisted RSS/Atom security feeds, keyword-filter, and notify on
        unseen items via the same Telegram path.
      '';

      interval = lib.mkOption {
        type = lib.types.str;
        default = "12h";
        description = "How often to poll feeds (`OnUnitActiveSec`).";
      };

      keywords = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "openssh"
          "openssl"
          "glibc"
          "musl"
          "linux"
          "sudo"
          "systemd"
          "pam"
          "nixos"
          "nixpkgs"
          "ssh"
          "curl"
          "nginx"
          "postgres"
          "docker"
          "password"
          "authentication"
          "remote code"
          "rce"
        ];
        description = "Case-insensitive substrings; an item must match at least one.";
      };

      sources = lib.mkOption {
        type = lib.types.listOf (
          lib.types.submodule {
            options = {
              name = lib.mkOption {
                type = lib.types.str;
                description = "Short label used in notifications and dedup keys.";
              };
              url = lib.mkOption {
                type = lib.types.str;
                description = "RSS or Atom feed URL.";
              };
            };
          }
        );
        default = [
          {
            name = "oss-security";
            url = "https://seclists.org/rss/oss-sec.rss";
          }
          {
            name = "nixos-security";
            url = "https://discourse.nixos.org/c/announcements/security/27.rss";
          }
          {
            name = "nixos-blog";
            url = "https://nixos.org/blog/announcements-rss.xml";
          }
        ];
        description = ''
          Allowlisted RSS/Atom sources. Failed fetches fail soft.
          OpenSSH/Alpine announce traffic usually shows up on oss-security;
          add extra URLs here if you want dedicated feeds.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      assertions = [
        {
          assertion =
            !notifyCfg.enable
            || agentTelegramEnabled
            || (notifyCfg.token-file != null && notifyCfg.chat-ids != [ ]);
          message = ''
            my.services.vuln-monitor.notify.telegram.enable requires
            telegram-bots.instances.agent.enable, or a legacy token-file + chat-ids.
          '';
        }
      ];

      systemd.services.vuln-monitor = {
        description = "vulnix system CVE scan + notify on new high/critical findings";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe scanScript;
          StateDirectory = "vuln-monitor";
          Nice = 10;
          IOSchedulingClass = "best-effort";
          IOSchedulingPriority = 6;
        };
      };

      systemd.timers.vuln-monitor = {
        description = "vulnix CVE scan timer";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = cfg.schedule;
          Persistent = true;
          RandomizedDelaySec = "30min";
          Unit = "vuln-monitor.service";
        };
      };

      systemd.tmpfiles.rules = [
        "d ${userDir} 0755 ${env.user} users -"
        "d ${alertsDir} 0755 ${env.user} users -"
      ];

      my.services.appctl.services.vuln-monitor = {
        description = "vuln-monitor timers";
        units = [ "vuln-monitor.timer" ]
          ++ lib.optional feedsCfg.enable "vuln-monitor-feeds.timer";
        oomScoreAdjust = null;
      };
    }

    {
      # Leaf-level mkIf: buttonsOn reads instances.agent.enable, so the attr path
      # itself must not be conditional.
      my.services.telegram-bots.instances.agent.callbackCommand = lib.mkIf buttonsOn {
        package = callbackPackage;
        timeoutSec = 120;
      };
    }

    (lib.mkIf feedsCfg.enable {
      systemd.services.vuln-monitor-feeds = {
        description = "Security feed poller (keyword-filtered) for vuln-monitor";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe feedsScript;
          StateDirectory = "vuln-monitor";
          Nice = 10;
        };
      };

      systemd.timers.vuln-monitor-feeds = {
        description = "Security feed poller timer";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "20min";
          OnUnitActiveSec = feedsCfg.interval;
          Persistent = true;
          RandomizedDelaySec = "10min";
          Unit = "vuln-monitor-feeds.service";
        };
      };
    })

    (lib.mkIf triageCfg.enable {
      assertions = [
        {
          assertion = grokOn;
          message = "my.services.vuln-monitor.triage.enable requires my.programs.grok.enable.";
        }
      ];

      # Timer-only: agent Reads $VULN_SKILL/SKILL.md from the store (not skill-dirs).
      # Root oneshots call runuser; the user-owned ${userDir} (tmpfiles above)
      # holds the worktree.
    })
  ]);
}
