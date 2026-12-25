#!/usr/bin/env bash
# Fail headless grok consumers early with a clear message. Existence check only
# (auth.json is never read); an expired login still fails inside grok.
set -eu
[ -n "${XAI_API_KEY:-}" ] && exit 0
[ -s "${GROK_HOME:-$HOME/.grok}/auth.json" ] && exit 0
echo "grok is not signed in: run \`grok login\` (no browser: \`grok login --device-code\`) as ${USER:-this user}, or set XAI_API_KEY." >&2
exit 1
