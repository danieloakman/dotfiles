#!/usr/bin/env bash
# Tests for _lib.sh with stubbed cursor-agent / telegram-bots / expenses CLI.
# Run: bash modules/services/telegram-bots/tests/test_lib.sh (needs jq, python3)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fails=0

# Stubs: cursor-agent prints $STUB_CURSOR_OUT and records its prompt;
# telegram-bots ask prints $STUB_CHOICE; expenses CLI appends to $tmp/expenses.log.
cat >"$tmp/cursor" <<'S'
#!/usr/bin/env bash
printf '%s' "${@: -1}" >"$STUB_DIR/prompt"
printf '%s' "$STUB_CURSOR_OUT"
S
cat >"$tmp/telegram-bots" <<'S'
#!/usr/bin/env bash
printf '%s\n' "${@: -1}" >>"$STUB_DIR/asks"
printf '%s' "${STUB_CHOICE:-confirm}"
S
cat >"$tmp/expenses" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$STUB_DIR/expenses.log"
echo "Logged $*"
S
chmod +x "$tmp"/cursor "$tmp"/telegram-bots "$tmp"/expenses

export STUB_DIR="$tmp" CURSOR_AGENT="$tmp/cursor" EXPENSES_SPREADSHEET="$tmp/expenses"
export PATH="$tmp:$PATH" TELEGRAM_BOTS_INSTANCE=brown-fam TELEGRAM_BOTS_USER_ID=2
export TELEGRAM_BOTS_CONTEXT='{"payers":[{"name":"Dan","aliases":["daniel"],"telegramId":1},{"name":"Trotty","aliases":["sheridan"],"telegramId":2}]}'
# shellcheck disable=SC1091
source "$here/../_lib.sh"

reset() { rm -f "$tmp/prompt" "$tmp/asks" "$tmp/expenses.log"; }
check() { # name, haystack, needle
  if [[ "$2" == *"$3"* ]]; then echo "ok   $1"; else echo "FAIL $1: missing '$3' in: $2"; fails=$((fails + 1)); fi
}

# Multi-expense: one prompt, both logged.
reset
export STUB_CURSOR_OUT='{"action":"expenses","expenses":[{"amount":13.49,"description":"Too Good To Go"},{"amount":"37.50","description":"Oporto"}]}'
export TELEGRAM_BOTS_TEXT=$'@BrownFamBot $13.49 too good to go- I paid\n\n$37.50 Oporto- I paid'
out="$(bf_handle_default @BrownFamBot '$13.49' too)"
check "multi: prompt has raw newlines" "$(cat "$tmp/prompt")" $'go- I paid\n\n$37.50'
check "multi: single ask lists both" "$(cat "$tmp/asks")" "Log 2 expenses?"
check "multi: first logged" "$(cat "$tmp/expenses.log")" "--paid-by Trotty 13.49 Too Good To Go"
check "multi: second logged" "$(cat "$tmp/expenses.log")" "--paid-by Trotty 37.50 Oporto"
check "multi: output" "$out" "Logged add --paid-by Trotty 37.50 Oporto"
[ "$(grep -c "^Log " "$tmp/asks")" -eq 1 ] || { echo "FAIL multi: expected one ask"; fails=$((fails + 1)); }

# Multi-expense cancelled: nothing logged.
reset
STUB_CHOICE=cancel bf_handle_default x >/dev/null
[ ! -e "$tmp/expenses.log" ] && echo "ok   multi: cancel logs nothing" || { echo "FAIL multi cancel"; fails=$((fails + 1)); }

# Explicit payer names resolve per expense.
reset
export STUB_CURSOR_OUT='{"action":"expenses","expenses":[{"amount":"5","description":"a","payer":"dan"},{"amount":"6","description":"b"}]}'
bf_handle_default x >/dev/null
check "multi: per-expense payer" "$(cat "$tmp/expenses.log")" "--paid-by Dan 5 a"
check "multi: sender fallback" "$(cat "$tmp/expenses.log")" "--paid-by Trotty 6 b"

# Unknown payer blocks the whole batch.
reset
export STUB_CURSOR_OUT='{"action":"expenses","expenses":[{"amount":"5","description":"a","payer":"bob"}]}'
out="$(bf_handle_default x)"
check "multi: unknown payer reported" "$out" "don't know a payer named bob"
[ ! -e "$tmp/expenses.log" ] && echo "ok   multi: unknown payer logs nothing" || { echo "FAIL unknown payer"; fails=$((fails + 1)); }

# Reply chain: reply-to text reaches the interpreter, answer builds the action.
reset
unset TELEGRAM_BOTS_TEXT
export TELEGRAM_BOTS_REPLY_TO_TEXT='Log both the $13.49 Too Good To Go and $37.50 Oporto, or just one?'
export STUB_CURSOR_OUT='{"action":"expenses","expenses":[{"amount":"13.49","description":"Too Good To Go"},{"amount":"37.50","description":"Oporto"}]}'
bf_handle_default Both >/dev/null
check "reply: prompt carries replied-to text" "$(cat "$tmp/prompt")" "or just one?"
check "reply: prompt carries answer" "$(cat "$tmp/prompt")" "Message: Both"
check "reply: logged both" "$(cat "$tmp/expenses.log")" "Oporto"

# No reply context: prompt has no reply section.
reset
unset TELEGRAM_BOTS_REPLY_TO_TEXT
export STUB_CURSOR_OUT='{"action":"none","reply":"which?"}'
out="$(bf_handle_default hello)"
[[ "$(cat "$tmp/prompt")" != *"reply to an earlier"* ]] && echo "ok   no reply context" || { echo "FAIL no reply ctx"; fails=$((fails + 1)); }
check "none: clarify text" "$out" "which?"

# Single expense still works.
reset
export STUB_CURSOR_OUT='{"action":"expense","amount":"9","description":"coffee"}'
bf_handle_default coffee >/dev/null
check "single: logged" "$(cat "$tmp/expenses.log")" "--paid-by Trotty 9 coffee"

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
