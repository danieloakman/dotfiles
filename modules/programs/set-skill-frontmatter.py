"""Usage: set-skill-frontmatter.py SKILL.md [--disable-model-invocation|--dmi] [DESCRIPTION]

Rewrite skill YAML frontmatter. When DESCRIPTION is given, replace
`description` (including multi-line values). With --disable-model-invocation
(or --dmi), force `disable-model-invocation: true`. Without that flag, remove
any existing `disable-model-invocation` so the skill stays model-invocable.
Assumes flat Claude skill frontmatter (name/description/disable-model-invocation);
nested YAML is not handled.
"""
import json
import re
import sys
from pathlib import Path

args = sys.argv[1:]
if not args:
    raise SystemExit(__doc__.strip())

path = Path(args.pop(0))
dmi = False
desc = None
for arg in args:
    if arg in ("--disable-model-invocation", "--dmi"):
        dmi = True
    elif desc is None:
        desc = arg
    else:
        raise SystemExit(f"unexpected argument: {arg}")

text = path.read_text()
m = re.match(r"---\n(.*?\n)---\n", text, re.S)
if not m:
    raise SystemExit(f"{path}: no YAML frontmatter")
lines = m.group(1).splitlines()

out, i = [], 0
while i < len(lines):
    line = lines[i]
    top = re.match(r"([A-Za-z0-9_-]+):", line)
    key = top.group(1) if top else None
    # Always strip existing DMI; re-append only when --dmi was requested.
    if key == "disable-model-invocation" or (key == "description" and desc is not None):
        i += 1
        while i < len(lines) and (lines[i].startswith((" ", "\t")) or not lines[i].strip()):
            i += 1
        continue
    out.append(line)
    i += 1

if desc is not None:
    out.insert(1 if out and out[0].startswith("name:") else 0, f"description: {json.dumps(desc)}")
if dmi:
    out.append("disable-model-invocation: true")
path.write_text("---\n" + "\n".join(out) + "\n---\n" + text[m.end():])
