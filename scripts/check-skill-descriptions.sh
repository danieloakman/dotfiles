#!/usr/bin/env bash
# Fail if a tracked SKILL.md lacks name/description or its description exceeds MAX chars.
# Descriptions are always-on context, so keep them short.
set -euo pipefail
MAX="${SKILL_DESC_MAX:-400}"
cd "$(git rev-parse --show-toplevel)"
fail=0
count=0
while IFS= read -r f; do
  count=$((count + 1))
  # Frontmatter only (between the first two --- lines).
  fm=$(awk 'NR==1 && $0!="---"{exit} NR>1 && $0=="---"{exit} NR>1{print}' "$f")
  if ! grep -q '^name: *[^ ]' <<<"$fm"; then
    echo "$f: missing name" >&2; fail=1
  fi
  # description: inline value, or folded/literal block of indented lines.
  desc=$(awk '
    /^description:/ { sub(/^description: *>?-?\|?-? */, ""); d=$0; on=1; next }
    on && /^[ \t]+/ { sub(/^[ \t]+/, ""); d = d (d ? " " : "") $0; next }
    on { on=0 }
    END { print d }' <<<"$fm")
  len=${#desc}
  if [ "$len" -eq 0 ]; then
    echo "$f: missing description" >&2; fail=1
  elif [ "$len" -gt "$MAX" ]; then
    echo "$f: description $len chars (max $MAX)" >&2; fail=1
  fi
done < <(git ls-files '*SKILL.md')
[ "$fail" -eq 0 ] && echo "$count skill descriptions OK (max $MAX)"
exit "$fail"
