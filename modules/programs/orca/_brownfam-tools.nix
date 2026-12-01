# Fixed-flag wrappers + PreToolUse allowlist guard for the `brownfam` Orca bot.
# The bot may only run these (exact store paths); flags it must not control
# (attendees, calendar/tasklist ids, credentials, dates) are pinned here.
{ pkgs, lib, exes, chatIds }:
let
  inherit (exes) expensesSpreadsheet gwsExe telegramBotsExe credentialsFile;

  mk = name: text: pkgs.writeShellApplication {
    inherit name text;
    excludeShellChecks = [ "SC2016" ];
    runtimeInputs = with pkgs; [ coreutils jq gnugrep ];
  };

  # `created.jsonl` records what the bot added, so undo only touches those.
  common = ''
    state_dir=''${XDG_STATE_HOME:-$HOME/.local/state}/brownfam-bot
    created=$state_dir/created.jsonl
    mkdir -p "$state_dir"
    touch "$created"
    die() { echo "$*" >&2; exit 1; }
    no_flag() { case "$1" in -*) die "argument must not start with '-': $1" ;; esac; }
    # created_has <jq select filter> [jq args]: exit 0 if a record matches
    created_has() {
      local f=$1; shift
      [ -n "$(jq -c "$@" "select($f)" "$created")" ]
    }
    # forget <jq select filter> [jq args]: drop the first matching record
    forget() {
      local f=$1 tmp; shift
      tmp=$(mktemp "$state_dir/.c.XXXXXX")
      jq -c "$@" -s '
        reduce .[] as $r ({out: [], done: false};
          if (.done | not) and ($r | '"$f"') then .done = true else .out += [$r] end)
        | .out[]' "$created" >"$tmp" || { rm -f "$tmp"; return 1; }
      mv -f "$tmp" "$created"
    }
    export GOOGLE_WORKSPACE_CLI_CREDENTIALS_FILE=${lib.escapeShellArg credentialsFile}
  '';

  # brownfam-reply <chat-id>, text on stdin.
  reply = mk "brownfam-reply" ''
    [ $# -eq 1 ] || { echo "usage: brownfam-reply <chat-id> (text on stdin)" >&2; exit 1; }
    case "$1" in
      ${lib.concatMapStringsSep "|" toString chatIds}) ;;
      *) echo "chat id not allowed" >&2; exit 1 ;;
    esac
    head -c 3500 | ${lib.escapeShellArg telegramBotsExe} --instance brown-fam notify --role BrownFam --chat-id "$1"
  '';

  # brownfam-expense add <Dan|Trotty> <amount> <description> | remove <payer> <date> <amount> <description>
  expense = mk "brownfam-expense" ''
    ${common}
    usage() { die "usage: brownfam-expense add <Dan|Trotty> <amount> <description> | remove <Dan|Trotty> <YYYY-MM-DD> <amount> <description>"; }
    payer_ok() { case "$1" in Dan|Trotty) ;; *) die "payer must be Dan or Trotty" ;; esac; }
    amount_ok() { [[ $1 =~ ^[0-9]+(\.[0-9]{1,2})?$ ]] || die "amount must be a number like 15 or 15.50"; }
    [ $# -ge 1 ] || usage
    cmd=$1; shift
    case "$cmd" in
      add)
        [ $# -eq 3 ] || usage
        payer_ok "$1"; amount_ok "$2"; no_flag "$3"
        date=$(TZ=Australia/Sydney date +%Y-%m-%d)
        out=$(${lib.escapeShellArg expensesSpreadsheet} add --paid-by "$1" --date "$date" "$2" "$3")
        jq -nc --arg p "$1" --arg d "$date" --arg a "$2" --arg t "$3" \
          '{kind:"expense",payer:$p,date:$d,amount:$a,description:$t}' >>"$created"
        echo "''${out:-Logged $2 $1.}"
        ;;
      remove)
        [ $# -eq 4 ] || usage
        payer_ok "$1"; amount_ok "$3"; no_flag "$4"
        [[ $2 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "date must be YYYY-MM-DD"
        m='.kind == "expense" and .payer == $p and .date == $d and .amount == $a and .description == $t'
        created_has "$m" --arg p "$1" --arg d "$2" --arg a "$3" --arg t "$4" \
          || die "not an expense this bot added; refusing"
        ${lib.escapeShellArg expensesSpreadsheet} remove --paid-by "$1" --date "$2" "$3" "$4" >/dev/null
        forget "$m" --arg p "$1" --arg d "$2" --arg a "$3" --arg t "$4"
        echo "Removed $3 $1."
        ;;
      *) usage ;;
    esac
  '';

  # brownfam-task add <title> [due RFC3339] | undo <id>
  task = mk "brownfam-task" ''
    ${common}
    usage() { die "usage: brownfam-task add <title> [due-RFC3339] | undo <task-id>"; }
    [ $# -ge 1 ] || usage
    cmd=$1; shift
    case "$cmd" in
      add)
        [ $# -ge 1 ] && [ $# -le 2 ] || usage
        no_flag "$1"
        params='{"tasklist":"@default"}'
        if [ $# -eq 2 ]; then
          [[ $2 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+(Z|[+-][0-9]{2}:[0-9]{2})$ ]] || die "due must be RFC3339"
          body=$(jq -nc --arg t "$1" --arg d "$2" '{title:$t,due:$d}')
        else
          body=$(jq -nc --arg t "$1" '{title:$t}')
        fi
        out=$(${lib.escapeShellArg gwsExe} tasks tasks insert --params "$params" --json "$body")
        id=$(jq -r '.id // empty' <<<"$out")
        if [ -n "$id" ]; then
          jq -nc --arg id "$id" '{kind:"task",id:$id}' >>"$created"
          echo "Added task: $1 (id $id)"
        else
          echo "Added task: $1 (no id recorded; cannot undo)"
        fi
        ;;
      undo)
        [ $# -eq 1 ] || usage
        [[ $1 =~ ^[A-Za-z0-9_-]+$ ]] || die "bad task id"
        created_has '.kind == "task" and .id == $id' --arg id "$1" \
          || die "not a task this bot added; refusing"
        if ! err=$(${lib.escapeShellArg gwsExe} tasks tasks delete --params "$(jq -nc --arg id "$1" '{tasklist:"@default",task:$id}')" 2>&1); then
          case "$err" in *notFound*|*404*|*410*) ;; *) die "delete failed" ;; esac
        fi
        forget '.kind == "task" and .id == $id' --arg id "$1"
        echo "Removed task."
        ;;
      *) usage ;;
    esac
  '';

  # brownfam-cal add <summary> <start> <end> | undo <event-id>
  cal = mk "brownfam-cal" ''
    ${common}
    usage() { die "usage: brownfam-cal add <summary> <start-RFC3339> <end-RFC3339> | undo <event-id>"; }
    rfc='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+(Z|[+-][0-9]{2}:[0-9]{2})$'
    [ $# -ge 1 ] || usage
    cmd=$1; shift
    case "$cmd" in
      add)
        [ $# -eq 3 ] || usage
        no_flag "$1"
        [[ $2 =~ $rfc ]] && [[ $3 =~ $rfc ]] || die "start/end must be RFC3339"
        out=$(${lib.escapeShellArg gwsExe} calendar +insert --calendar primary \
          --summary "$1" --start "$2" --end "$3")
        id=$(jq -r '.id // empty' <<<"$out")
        if [ -n "$id" ]; then
          jq -nc --arg id "$id" '{kind:"event",id:$id}' >>"$created"
          echo "Added $1 (id $id)."
        else
          echo "Added $1 (no id recorded; cannot undo)."
        fi
        ;;
      undo)
        [ $# -eq 1 ] || usage
        [[ $1 =~ ^[A-Za-z0-9_-]+$ ]] || die "bad event id"
        created_has '.kind == "event" and .id == $id' --arg id "$1" \
          || die "not an event this bot added; refusing"
        if ! err=$(${lib.escapeShellArg gwsExe} calendar events delete --params "$(jq -nc --arg id "$1" '{calendarId:"primary",eventId:$id}')" 2>&1); then
          case "$err" in *notFound*|*404*|*410*) ;; *) die "delete failed" ;; esac
        fi
        forget '.kind == "event" and .id == $id' --arg id "$1"
        echo "Removed event."
        ;;
      *) usage ;;
    esac
  '';

  tools = { inherit reply expense task cal; };
  exeOf = p: lib.getExe p;

  # PreToolUse hook: exit 2 (blocks before permission rules, any mode) unless the
  # call is the brownfam-admin Skill, or Bash running exactly one wrapper with plain/single-quoted args
  # (reply: `<reply> <chat-id> <<'BFEOF'` heredoc, no early terminator line).
  guard = pkgs.writeShellApplication {
    name = "brownfam-guard";
    excludeShellChecks = [ "SC2329" ];
    runtimeInputs = with pkgs; [ coreutils jq gnugrep ];
    text = ''
      # Fail closed: exit 1 is non-blocking in Claude Code, so map any
      # failure (jq, unset var, errexit) to exit 2.
      on_exit() { local rc=$?; [ "$rc" -eq 0 ] || exit 2; }
      trap on_exit EXIT
      input=$(cat)
      tool=$(jq -r '.tool_name // empty' <<<"$input")
      deny() { echo "brownfam: blocked ($1). Only the wrapper commands from the brownfam-admin skill are allowed." >&2; exit 2; }
      allow() { echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}'; exit 0; }
      if [ "$tool" = Skill ]; then
        [ "$(jq -r '.tool_input.skill // empty' <<<"$input")" = brownfam-admin ] && allow
        deny "skill"
      fi
      [ "$tool" = Bash ] || deny "tool $tool"
      cmd=$(jq -r '.tool_input.command // empty' <<<"$input")
      bare="[A-Za-z0-9_.,:+@%=/-]+"
      arg="($bare|'[^']*')"
      single_re="^(${lib.concatMapStringsSep "|" exeOf [ expense task cal ]})( +$arg)*$"
      reply_head="^${exeOf reply} +[0-9]+ +<<'BFEOF'$"
      case "$cmd" in
        *$'\n'*)
          first=''${cmd%%$'\n'*}
          rest=''${cmd#*$'\n'}
          [[ $first =~ $reply_head ]] || deny "multi-line command"
          rest=''${rest%$'\n'}
          [ "''${rest##*$'\n'}" = BFEOF ] || deny "heredoc must end with BFEOF"
          body=''${rest%BFEOF}
          printf '%s' "$body" | grep -qx BFEOF && deny "early heredoc terminator"
          allow
          ;;
      esac
      [[ $cmd =~ $single_re ]] || deny "command"
      allow
    '';
  };
in
tools // { inherit guard; }
