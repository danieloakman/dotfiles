#!/usr/bin/env bash
# After `tack update claude-code-manifest`: open a PR only if the pinned version changed.
set -euo pipefail

lock=.tack/pins.lock.json
new=$(jq -r '.["claude-code-manifest"].version' "$lock")
old=$(git show "HEAD:$lock" | jq -r '.["claude-code-manifest"].version')

if [ "$new" = "$old" ]; then
  echo "claude-code-manifest unchanged at $old"
  exit 0
fi
echo "claude-code-manifest: $old -> $new"
[ "${DRY_RUN:-}" = 1 ] && exit 0

branch="update-claude-code-$new"
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git checkout -b "$branch"
git add "$lock"
git commit -m "Update claude-code to $new"
git push --force origin "$branch"
if [ -z "$(gh pr list --head "$branch" --json number --jq '.[]')" ]; then
  gh pr create --base main --head "$branch" \
    --title "Update claude-code to $new" \
    --body "Bumps the \`claude-code-manifest\` tack pin from $old to $new (\`tack update claude-code-manifest\`)."
fi
