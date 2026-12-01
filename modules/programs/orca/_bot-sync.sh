# Applies Nix-managed files to ~/.orca/bots/<folder>. See _bots.nix.
# Soft-fails (warn + exit 0): must never abort home-manager activation.
folder="" display="" purpose="" soul="" seed="" settings=""
static=() skills=()
while [ $# -gt 0 ]; do
  case "$1" in
    --folder) folder=$2 ;;
    --display) display=$2 ;;
    --purpose) purpose=$2 ;;
    --soul) soul=$2 ;;
    --seed) seed=$2 ;;
    --settings) settings=$2 ;;
    --static) static+=("$2") ;;
    --skill) skills+=("$2") ;;
    *) echo "orca.bots: unknown arg $1" >&2; exit 0 ;;
  esac
  shift 2
done

root=${ORCA_BOTS_ROOT:-$HOME/.orca/bots}
dir=$root/$folder
state=${XDG_STATE_HOME:-$HOME/.local/state}/orca-bots

warn() { echo "orca.bots[$folder]: $*" >&2; }

# Only act on a folder Orca created (bot.json is written by Orca). Never
# pre-create it: Orca would then pick <folder>-2 for the new bot.
if [ ! -f "$dir/bot.json" ]; then
  warn "no bot yet; skipping. Create it (owner accepts the card), then re-run switch:"
  warn "  orca bot create --offer --name $(printf '%q' "$display") --purpose $(printf '%q' "$purpose")"
  exit 0
fi

# Atomic replace of a real file from a temp file, keeping the original mode.
replace_file() { # <tmp> <dest>
  if [ -e "$2" ]; then chmod --reference="$2" "$1"; else chmod 644 "$1"; fi
  mv -f "$1" "$2"
}

# --- SOUL.md: managed block ---------------------------------------------------
if [ -n "$soul" ]; then
  f=$dir/SOUL.md
  begin=$(head -n1 "$soul")
  end=$(tail -n1 "$soul")
  if [ -L "$f" ]; then
    warn "SOUL.md is a symlink; skipping"
  elif [ ! -f "$f" ]; then
    warn "SOUL.md missing; skipping"
  elif grep -qxF "$begin" "$f" && ! awk -v b="$begin" -v e="$end" \
    '$0 == b && !sb { sb = NR } $0 == e && sb && !se { se = NR } END { exit !(sb && se) }' "$f"; then
    warn "SOUL.md has a begin marker without a later end marker; skipping"
  else
    tmp=$(mktemp "$dir/.SOUL.md.nix.XXXXXX")
    awk -v begin="$begin" -v end="$end" -v blockfile="$soul" '
      BEGIN { while ((getline l < blockfile) > 0) blk = blk l "\n" }
      $0 == begin && !found { printf "%s", blk; skip = 1; found = 1; next }
      skip { if ($0 == end) skip = 0; next }
      { print }
      END { if (!found) { if (NR > 0) print ""; printf "%s", blk } }
    ' "$f" >"$tmp"
    if cmp -s "$tmp" "$f"; then rm -f "$tmp"; else replace_file "$tmp" "$f"; echo "orca.bots[$folder]: SOUL.md block updated"; fi
  fi
fi

# --- memory/static-*.md (store symlinks) -------------------------------------
if [ ${#static[@]} -gt 0 ] || [ -n "$(find "$dir/memory" -maxdepth 1 -name 'static-*.md' -print -quit 2>/dev/null)" ]; then
  mkdir -p "$dir/memory"
  declare -A want_static=()
  for kv in "${static[@]}"; do
    n=${kv%%=*} src=${kv#*=}
    want_static["$n.md"]=1
    t=$dir/memory/$n.md
    if [ -e "$t" ] && [ ! -L "$t" ]; then warn "$t is a real file; skipping"; continue; fi
    ln -sfn "$src" "$t"
  done
  for t in "$dir"/memory/static-*.md; do
    [ -L "$t" ] || continue
    case "$(readlink "$t")" in /nix/store/*) ;; *) continue ;; esac
    [ -n "${want_static[$(basename "$t")]:-}" ] || rm -f "$t"
  done
fi

# --- skills (real dirs, SKILL.md symlink) --------------------------------------
if [ ${#skills[@]} -gt 0 ] || [ -n "$(find "$dir/skills" -mindepth 2 -maxdepth 2 -name SKILL.md -print -quit 2>/dev/null)" ]; then
  if [ -L "$dir/skills" ]; then
    warn "skills/ is a symlink; skipping skills"
  else
    mkdir -p "$dir/skills"
    declare -A want_skill=()
    for kv in "${skills[@]}"; do
      n=${kv%%=*} src=${kv#*=}
      want_skill["$n"]=1
      d=$dir/skills/$n
      if [ -L "$d" ]; then warn "skills/$n is a symlink; skipping"; continue; fi
      mkdir -p "$d"
      if [ -e "$d/SKILL.md" ] && [ ! -L "$d/SKILL.md" ]; then warn "skills/$n/SKILL.md is a real file; skipping"; continue; fi
      ln -sfn "$src" "$d/SKILL.md"
    done
    for s in "$dir"/skills/*/SKILL.md; do
      [ -L "$s" ] || continue
      case "$(readlink "$s")" in /nix/store/*) ;; *) continue ;; esac
      n=$(basename "$(dirname "$s")")
      if [ -z "${want_skill[$n]:-}" ]; then rm -f "$s"; rmdir "$(dirname "$s")" 2>/dev/null || true; fi
    done
  fi
fi

# --- MEMORY.md seed (once, append-only) ----------------------------------------
if [ -n "$seed" ] && [ ! -e "$state/$folder.seeded" ]; then
  f=$dir/MEMORY.md
  if [ -f "$f" ] && [ ! -L "$f" ]; then
    tmp=$(mktemp "$dir/.MEMORY.md.nix.XXXXXX")
    cp "$f" "$tmp"
    [ -z "$(tail -c1 "$f")" ] || echo >>"$tmp"
    while IFS= read -r line || [ -n "$line" ]; do
      [ -n "$line" ] || continue
      grep -qxF -- "$line" "$f" || printf '%s\n' "$line" >>"$tmp"
    done <"$seed"
    replace_file "$tmp" "$f"
    mkdir -p "$state"
    : >"$state/$folder.seeded"
    echo "orca.bots[$folder]: MEMORY.md seeded"
  else
    warn "MEMORY.md missing or symlink; seed deferred"
  fi
fi

# --- .claude/settings.json (real file, Nix-owned) ------------------------------
if [ -n "$settings" ]; then
  d=$dir/.claude
  f=$d/settings.json
  if [ -L "$d" ]; then
    warn ".claude is a symlink; skipping settings"
  else
    mkdir -p "$d"
    if ! cmp -s "$settings" "$f" 2>/dev/null || [ -L "$f" ]; then
      tmp=$(mktemp "$d/.settings.json.nix.XXXXXX")
      cp "$settings" "$tmp"
      replace_file "$tmp" "$f"
      echo "orca.bots[$folder]: .claude/settings.json written"
    fi
  fi
fi
