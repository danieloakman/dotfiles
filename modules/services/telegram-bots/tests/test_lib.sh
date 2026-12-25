#!/usr/bin/env bash
# Tests for _lib.sh with stubbed grok / telegram-bots / expenses CLI / gws.
# Run: bash modules/services/telegram-bots/tests/test_lib.sh (needs jq, python3, flock)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fails=0

# Stubs. grok prints $STUB_GROK_OUT, records its prompt and (when
# STUB_PRESS_AUTO=1) presses Auto-confirm on the working message mid-run.
# telegram-bots post logs {edit,buttons,text} per call and prints a message id.
# expenses/gws record calls; gws insert prints an id.
cat >"$tmp/grok" <<'S'
#!/usr/bin/env bash
printf '%s' "${@: -1}" >"$STUB_DIR/prompt"
printf '%s\n' "${@:1:$#-1}" >"$STUB_DIR/argv"
if [ "${STUB_PRESS_AUTO:-}" = 1 ]; then
  "$STUB_DIR/press" "w:$(basename "$BF_STATE_DIR"/*.json .json)"
fi
printf '%s' "$STUB_GROK_OUT"
S
cat >"$tmp/telegram-bots" <<'S'
#!/usr/bin/env bash
[ "$3" = post ] || { echo "unexpected: $*" >&2; exit 2; }
edit="" buttons=() text=""
shift 3
while [ $# -gt 0 ]; do
  case "$1" in
    --chat-id) shift 2 ;;
    --edit-message-id) edit="$2"; shift 2 ;;
    --button) buttons+=("$2"); shift 2 ;;
    --) text="$2"; shift 2 ;;
    *) shift ;;
  esac
done
bj="$(printf '%s\n' "${buttons[@]:-}" | jq -R . | jq -sc 'map(select(. != ""))')"
jq -nc --arg edit "$edit" --arg text "$text" --argjson buttons "$bj" \
  '{edit:$edit,text:$text,buttons:$buttons}' >>"$STUB_DIR/posts.log"
if [ -n "$edit" ]; then echo "$edit"; else
  n=$(($(cat "$STUB_DIR/mid" 2>/dev/null || echo 100) + 1)); echo "$n" >"$STUB_DIR/mid"; echo "$n"
fi
S
cat >"$tmp/expenses" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$STUB_DIR/expenses.log"
if [ "$1" = remove ] && [ -n "${STUB_REMOVE_FAIL:-}" ]; then echo boom >&2; exit 1; fi
echo "Logged $*"
S
cat >"$tmp/gws" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$STUB_DIR/gws.log"
# Real gws prints this notice on stderr for every call.
echo "Using keyring backend: keyring" >&2
case "$*" in
  *"tasks tasks insert"*) echo '{"id":"t1"}' ;;
  *"+insert"*) echo '{"id":"e1"}' ;;
esac
S
cat >"$tmp/press" <<'S'
#!/usr/bin/env bash
# press <callback data> [message id]
export TELEGRAM_BOTS_CALLBACK_DATA="$1" TELEGRAM_BOTS_CALLBACK_MESSAGE_ID="${2:-101}"
source "$LIB"
bf_handle_callback
S
chmod +x "$tmp"/grok "$tmp"/telegram-bots "$tmp"/expenses "$tmp"/gws "$tmp"/press

export STUB_DIR="$tmp" BF_AGENT="$tmp/grok" EXPENSES_SPREADSHEET="$tmp/expenses" GWS="$tmp/gws"
export LIB="$here/../_lib.sh" BF_STATE_DIR="$tmp/state"
# Fake login so the real gate passes without touching the user's ~/.grok.
unset XAI_API_KEY
export BF_REQUIRE_LOGIN="$here/../../../programs/grok/_require-login.sh" GROK_HOME="$tmp/grok-home"
mkdir -p "$GROK_HOME" && echo stub >"$GROK_HOME/auth.json"
export PATH="$tmp:$PATH" TELEGRAM_BOTS_INSTANCE=brown-fam TELEGRAM_BOTS_USER_ID=2
export TELEGRAM_BOTS_CONTEXT='{"payers":[{"name":"Dan","aliases":["daniel"],"telegramId":1},{"name":"Trotty","aliases":["sheridan"],"telegramId":2}]}'
# shellcheck disable=SC1091
source "$LIB"
today="$(bf_today)"

reset() {
  rm -rf "$tmp/prompt" "$tmp/posts.log" "$tmp/expenses.log" "$tmp/gws.log" "$tmp/mid" "$tmp/state"
  unset STUB_PRESS_AUTO STUB_REMOVE_FAIL
}
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
check() { # name, haystack, needle
  if [[ "$2" == *"$3"* ]]; then ok "$1"; else bad "$1: missing '$3' in: $2"; fi
}
refute() { # name, haystack, needle
  if [[ "$2" != *"$3"* ]]; then ok "$1"; else bad "$1: unexpected '$3' in: $2"; fi
}
count_lines() { if [ -e "$1" ]; then wc -l <"$1" | tr -d ' '; else echo 0; fi; }
post() { sed -n "${1}p" "$tmp/posts.log"; }       # nth post (1-based)
last_post() { tail -1 "$tmp/posts.log"; }
last_text() { last_post | jq -r .text; }
last_buttons() { last_post | jq -r '.buttons | join(" | ")'; }
rec_id() { basename "$BF_STATE_DIR"/*.json .json; }
press() { "$tmp/press" "$@"; }

# --- Working message first, Auto-confirm button ---
reset
export STUB_GROK_OUT='{"action":"expense","amount":"9","description":"coffee"}'
bf_handle_default coffee >/dev/null
id="$(rec_id)"
check "working: first post" "$(post 1 | jq -r .text)" "Working on it..."
check "working: auto button" "$(post 1 | jq -r '.buttons | join("|")')" "Auto-confirm=w:$id"
check "ready: edits working message" "$(post 2 | jq -r .edit)" "101"
check "ready: summary" "$(last_text)" "Log expense?"
check "ready: confirm/cancel buttons" "$(last_buttons)" "Confirm=c:$id:y | Cancel=c:$id:n"
[ ! -e "$tmp/expenses.log" ] && ok "ready: nothing logged before confirm" || bad "logged early"

# --- Guest-input flags on the grok call ---
argv=" $(tr '\n' ' ' <"$tmp/argv")"
for flag in "--permission-mode default" "--deny *" --disable-web-search --no-subagents --no-memory --no-wait-for-background; do
  check "grok argv: $flag" "$argv" " $flag "
done
refute "grok argv: no --trust" "$argv" "--trust"
refute "grok argv: no --always-approve" "$argv" "--always-approve"

# --- Confirm performs once, shows Undo ---
press "c:$id:y"
check "confirm: logged" "$(cat "$tmp/expenses.log")" "add --paid-by Trotty --date $today 9 coffee"
check "confirm: undo button" "$(last_buttons)" "Undo=u:$id"
press "c:$id:y"
[ "$(count_lines "$tmp/expenses.log")" -eq 1 ] && ok "confirm: idempotent" || bad "confirm ran twice"

# --- Undo reverts and is idempotent ---
press "u:$id"
check "undo: remove called" "$(cat "$tmp/expenses.log")" "remove --paid-by Trotty --date $today 9 coffee"
check "undo: message" "$(last_text)" "Undone:"
[ -z "$(last_buttons)" ] && ok "undo: no buttons" || bad "undo buttons remain"
press "u:$id"
[ "$(count_lines "$tmp/expenses.log")" -eq 2 ] && ok "undo: idempotent" || bad "undo ran twice"

# --- Cancel ---
reset
bf_handle_default coffee >/dev/null
id="$(rec_id)"
press "c:$id:n"
check "cancel: message" "$(last_text)" "Cancelled."
press "c:$id:y"
[ ! -e "$tmp/expenses.log" ] && ok "cancel: later confirm is a no-op" || bad "cancel then confirm logged"

# --- Auto-confirm pressed while working: performed on arrival, Undo shown ---
reset
export STUB_PRESS_AUTO=1
bf_handle_default coffee >/dev/null
id="$(rec_id)"
check "auto: logged without confirm" "$(cat "$tmp/expenses.log")" "add --paid-by Trotty --date $today 9 coffee"
check "auto: undo shown" "$(last_buttons)" "Undo=u:$id"
refute "auto: no confirm buttons" "$(cat "$tmp/posts.log")" "Confirm="
check "auto: working message acknowledged" "$(post 2 | jq -r .text)" "auto-confirm"
unset STUB_PRESS_AUTO
press "u:$id"
check "auto: undo works" "$(cat "$tmp/expenses.log")" "remove --paid-by Trotty"

# --- Auto-confirm pressed after the result arrived: no-op, Confirm/Cancel stay ---
reset
bf_handle_default coffee >/dev/null
id="$(rec_id)"
n="$(count_lines "$tmp/posts.log")"
press "w:$id"
[ "$(count_lines "$tmp/posts.log")" -eq "$n" ] && ok "late auto: message untouched" || bad "late auto edited message"
[ ! -e "$tmp/expenses.log" ] && ok "late auto: nothing logged" || bad "late auto logged"
check "late auto: still confirmable" "$(last_buttons)" "Confirm=c:$id:y"

# --- Concurrent presses decide once ---
reset
bf_handle_default coffee >/dev/null
id="$(rec_id)"
press "c:$id:y" & press "c:$id:y" & press "c:$id:y" & wait
[ "$(count_lines "$tmp/expenses.log")" -eq 1 ] && ok "race: concurrent confirm logs once" || bad "race: logged $(count_lines "$tmp/expenses.log") times"
press "u:$id" & press "u:$id" & wait
[ "$(grep -c '^remove' "$tmp/expenses.log")" -eq 1 ] && ok "race: concurrent undo removes once" || bad "race: undo ran many times"

# --- Multi-expense: one prompt, all logged, undo reverts all ---
reset
export STUB_GROK_OUT='{"action":"expenses","expenses":[{"amount":13.49,"description":"Too Good To Go"},{"amount":"37.50","description":"Oporto"}]}'
export TELEGRAM_BOTS_TEXT=$'@BrownFamBot $13.49 too good to go- I paid\n\n$37.50 Oporto- I paid'
bf_handle_default @BrownFamBot '$13.49' too >/dev/null
id="$(rec_id)"
check "multi: prompt has raw newlines" "$(cat "$tmp/prompt")" $'go- I paid\n\n$37.50'
check "multi: single summary lists both" "$(last_text)" "Log 2 expenses?"
[ ! -e "$tmp/expenses.log" ] && ok "multi: nothing logged before confirm" || bad "multi logged early"
press "c:$id:y"
check "multi: first logged" "$(cat "$tmp/expenses.log")" "--paid-by Trotty --date $today 13.49 Too Good To Go"
check "multi: second logged" "$(cat "$tmp/expenses.log")" "--paid-by Trotty --date $today 37.50 Oporto"
check "multi: one undo button" "$(last_buttons)" "Undo=u:$id"
press "u:$id"
check "multi: undo first" "$(cat "$tmp/expenses.log")" "remove --paid-by Trotty --date $today 13.49 Too Good To Go"
check "multi: undo second" "$(cat "$tmp/expenses.log")" "remove --paid-by Trotty --date $today 37.50 Oporto"

# --- Undo failure keeps Undo; retry only reverts what is left ---
reset
bf_handle_default x >/dev/null
id="$(rec_id)"
press "c:$id:y"
export STUB_REMOVE_FAIL=1
press "u:$id"
check "undo fail: reported" "$(last_text)" "Undo failed"
check "undo fail: button stays" "$(last_buttons)" "Undo=u:$id"
unset STUB_REMOVE_FAIL
press "u:$id"
check "undo retry: message" "$(last_text)" "Undone:"
[ "$(grep -c '^remove.*Oporto' "$tmp/expenses.log")" -eq 2 ] && ok "undo retry: item reverted" || bad "undo retry count"
unset TELEGRAM_BOTS_TEXT

# --- Per-expense payer names ---
reset
export STUB_GROK_OUT='{"action":"expenses","expenses":[{"amount":"5","description":"a","payer":"dan"},{"amount":"6","description":"b"}]}'
bf_handle_default x >/dev/null
press "c:$(rec_id):y"
check "multi: per-expense payer" "$(cat "$tmp/expenses.log")" "--paid-by Dan --date $today 5 a"
check "multi: sender fallback" "$(cat "$tmp/expenses.log")" "--paid-by Trotty --date $today 6 b"

# --- Unknown payer blocks the whole batch; working message becomes the error ---
reset
export STUB_GROK_OUT='{"action":"expenses","expenses":[{"amount":"5","description":"a","payer":"bob"}]}'
bf_handle_default x >/dev/null
check "multi: unknown payer reported" "$(last_text)" "don't know a payer named bob"
[ -z "$(last_buttons)" ] && ok "multi: error has no buttons" || bad "error buttons"
[ ! -e "$tmp/expenses.log" ] && ok "multi: unknown payer logs nothing" || bad "unknown payer logged"

# --- Reply chain ---
reset
export TELEGRAM_BOTS_REPLY_TO_TEXT='Log both the $13.49 Too Good To Go and $37.50 Oporto, or just one?'
export STUB_GROK_OUT='{"action":"expenses","expenses":[{"amount":"13.49","description":"Too Good To Go"},{"amount":"37.50","description":"Oporto"}]}'
bf_handle_default Both >/dev/null
press "c:$(rec_id):y"
check "reply: prompt carries replied-to text" "$(cat "$tmp/prompt")" "or just one?"
check "reply: prompt carries answer" "$(cat "$tmp/prompt")" "Message: Both"
check "reply: logged both" "$(cat "$tmp/expenses.log")" "Oporto"
unset TELEGRAM_BOTS_REPLY_TO_TEXT

# --- Clarification replaces the working message ---
reset
export STUB_GROK_OUT='{"action":"none","reply":"which?"}'
bf_handle_default hello >/dev/null
check "none: working message edited" "$(last_text)" "which?"
[ -z "$(last_buttons)" ] && ok "none: no buttons" || bad "none buttons"
[ "$(post 2 | jq -r .edit)" = 101 ] && ok "none: edits, not new message" || bad "none sent new message"

# --- Help text no longer promises a pre-save confirm ---
reset
export STUB_GROK_OUT='{"action":"none"}'
bf_handle_default hello >/dev/null
check "help: mentions Auto-confirm and Undo" "$(last_text)" "Auto-confirm while it works and Undo afterwards"
refute "help: old wording gone" "$(last_text)" "you confirm before it is saved"

# --- Forced commands get the same flow; task and calendar undo ---
reset
bf_handle_forced task buy milk >/dev/null
id="$(rec_id)"
check "forced: working first" "$(post 1 | jq -r .text)" "Working on it..."
check "forced: summary" "$(last_text)" "Add task?"
press "c:$id:y"
check "task: inserted" "$(cat "$tmp/gws.log")" "tasks tasks insert"
press "u:$id"
check "task: delete by id" "$(cat "$tmp/gws.log")" '"task":"t1"'
press "u:$id"
[ "$(grep -c 'tasks delete' "$tmp/gws.log")" -eq 1 ] && ok "task: undo idempotent" || bad "task undo repeated"

reset
export GWS="$tmp/gws"
bf_handle_forced calendar 2026-10-25 15:00 dentist >/dev/null
id="$(rec_id)"
press "c:$id:y"
press "u:$id"
check "calendar: delete by id" "$(cat "$tmp/gws.log")" '"eventId":"e1"'

# --- Regression: gws stderr notice must not break the result or drop Undo ---
reset
bf_handle_forced calendar 2026-10-25 15:00 dentist >/dev/null
id="$(rec_id)"
press "c:$id:y"
refute "stderr: no Failed result" "$(last_text)" "Failed"
refute "stderr: no keyring noise in message" "$(last_text)" "keyring"
check "stderr: undo button present" "$(last_buttons)" "Undo=u:$id"

# --- Bad callback ids and expired records ---
reset
press "u:../../etc/passwd"
[ ! -e "$tmp/posts.log" ] && ok "callback: invalid id ignored" || bad "invalid id handled"
press "c:aaaaaaaaaaaa:y" 77
check "callback: expired edits message" "$(last_post | jq -r .edit)" "77"
check "callback: expired text" "$(last_text)" "expired"

# --- Not signed in: clear message, grok never runs ---
reset
rm "$GROK_HOME/auth.json"
(bf_handle_default coffee) >/dev/null 2>&1 || true
check "no login: message" "$(last_text)" "grok login"
refute "no login: nothing to confirm" "$(last_buttons)" "Confirm="
[ ! -e "$tmp/prompt" ] && ok "no login: grok not run" || bad "no login: grok ran"
XAI_API_KEY=stub "$BF_REQUIRE_LOGIN" && ok "no login: XAI_API_KEY accepted" || bad "api key rejected"

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
