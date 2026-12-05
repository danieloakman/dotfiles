"""Usage: set-skill-frontmatter.py SKILL.md [DESCRIPTION]

Force `disable-model-invocation: true` in the YAML frontmatter and, when
DESCRIPTION is given, replace `description` (including multi-line values). Assumes flat Claude skill frontmatter
(name/description/disable-model-invocation); nested YAML is not handled.
"""
import json
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
desc = sys.argv[2] if len(sys.argv) > 2 else None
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
    if key == "disable-model-invocation" or (key == "description" and desc is not None):
        i += 1
        while i < len(lines) and (lines[i].startswith((" ", "\t")) or not lines[i].strip()):
            i += 1
        continue
    out.append(line)
    i += 1

if desc is not None:
    out.insert(1 if out and out[0].startswith("name:") else 0, f"description: {json.dumps(desc)}")
out.append("disable-model-invocation: true")
path.write_text("---\n" + "\n".join(out) + "\n---\n" + text[m.end():])
