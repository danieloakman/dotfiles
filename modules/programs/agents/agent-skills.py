#!/usr/bin/env python3
"""agent-skills: install skills from the nix-built skill store as copies.

Store manifest (JSON): {"skills": {name: {"path": store_path, "previous-names": [..]}}}
Path from $AGENT_SKILLS_MANIFEST.
"""

import argparse
import difflib
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

DMI_KEY = "disable-model-invocation"
FM_RE = re.compile(r"\A---\n(.*?\n)?---[ \t]*(?:\n|\Z)", re.S)


def die(msg):
    print(f"agent-skills: {msg}", file=sys.stderr)
    sys.exit(1)


# ---------- store ----------


def frontmatter_lines(text):
    m = FM_RE.match(text)
    return (m.group(1) or "").splitlines() if m else []


def parse_previous_names(text):
    """Read `previous-names` from flat frontmatter (inline [a, b] or block list)."""
    lines = frontmatter_lines(text)
    for i, line in enumerate(lines):
        m = re.match(r"previous-names:\s*(.*)$", line)
        if not m:
            continue
        rest = m.group(1).strip()
        if rest.startswith("["):
            return [s.strip().strip("'\"") for s in rest.strip("[]").split(",") if s.strip()]
        if rest:
            return [rest.strip("'\"")]
        out = []
        for nxt in lines[i + 1 :]:
            mm = re.match(r"\s+-\s*(.+)$", nxt)
            if not mm:
                break
            out.append(mm.group(1).strip().strip("'\""))
        return out
    return []


def parse_description(text):
    lines = frontmatter_lines(text)
    for i, line in enumerate(lines):
        m = re.match(r"description:\s*(.*)$", line)
        if not m:
            continue
        rest = m.group(1).strip()
        if rest in (">", ">-", "|", "|-", ""):
            parts = []
            for nxt in lines[i + 1 :]:
                if nxt and not nxt.startswith((" ", "\t")):
                    break
                parts.append(nxt.strip())
            return " ".join(p for p in parts if p)
        return rest.strip("'\"")
    return ""


def load_store():
    manifest = os.environ.get("AGENT_SKILLS_MANIFEST")
    if not manifest:
        die("AGENT_SKILLS_MANIFEST is not set")
    data = json.loads(Path(manifest).read_text())
    store = {}
    for name, ent in data["skills"].items():
        path = Path(ent["path"])
        skill_md = path / "SKILL.md"
        text = skill_md.read_text() if skill_md.is_file() else ""
        prev = list(dict.fromkeys(ent.get("previous-names", []) + parse_previous_names(text)))
        store[name] = {
            "path": path,
            "previous-names": prev,
            "description": parse_description(text),
        }
    return store


def resolve_installed(store, name):
    """Map a dir name to a store skill name (direct or via previous-names)."""
    if name in store:
        return name
    for sname, ent in store.items():
        if name in ent["previous-names"]:
            return sname
    return None


def lookup_request(store, name):
    sname = resolve_installed(store, name)
    if sname is None:
        die(f"unknown skill '{name}' (see `agent-skills list`)")
    return sname


# ---------- fs ----------


def copy_tree(src, dst):
    """Copy following symlinks; normalise perms (store is read-only)."""
    for root, dirs, files in os.walk(src, followlinks=True):
        rel = os.path.relpath(root, src)
        out = dst if rel == "." else dst / rel
        out.mkdir(parents=True, exist_ok=True)
        for f in files:
            s = Path(root) / f
            d = out / f
            shutil.copyfile(s, d)
            mode = 0o755 if os.access(s, os.X_OK) else 0o644
            os.chmod(d, mode)


def remove_path(p):
    if p.is_symlink() or p.is_file():
        p.unlink()
    elif p.exists():
        shutil.rmtree(p)


def read_dmi(skill_md):
    if not skill_md.is_file():
        return False
    return any(
        re.match(rf"{DMI_KEY}:\s*true\s*$", ln) for ln in frontmatter_lines(skill_md.read_text())
    )


def strip_dmi(text):
    m = FM_RE.match(text)
    if not m:
        return text
    kept = [ln for ln in (m.group(1) or "").splitlines() if not re.match(rf"{DMI_KEY}:", ln)]
    return "---\n" + "".join(ln + "\n" for ln in kept) + "---\n" + text[m.end() :]


def set_dmi(skill_md):
    text = skill_md.read_text()
    if not FM_RE.match(text):
        die(f"{skill_md}: no YAML frontmatter, cannot set {DMI_KEY}")
    text = strip_dmi(text)
    m = FM_RE.match(text)
    skill_md.write_text("---\n" + (m.group(1) or "") + f"{DMI_KEY}: true\n---\n" + text[m.end() :])


# ---------- target ----------


class Target:
    def __init__(self, skills_dir, mirror_root=None):
        self.dir = skills_dir
        # repo root when using the default project layout (enables .claude mirror)
        self.mirror_root = mirror_root

    def mirror(self, name):
        return self.mirror_root / ".claude" / "skills" / name if self.mirror_root else None


def git_toplevel():
    try:
        out = subprocess.run(
            ["git", "rev-parse", "--show-toplevel"],
            capture_output=True,
            text=True,
            check=True,
        ).stdout.strip()
        return Path(out) if out else None
    except (subprocess.CalledProcessError, FileNotFoundError):
        return None


def resolve_target(output, required=True):
    if output:
        return Target(Path(output).expanduser().resolve())
    top = git_toplevel()
    if top:
        return Target(top / ".agents" / "skills", mirror_root=top)
    bots = (Path.home() / ".orca" / "bots").resolve()
    cwd = Path.cwd().resolve()
    if bots in cwd.parents:
        bot = cwd.relative_to(bots).parts[0]
        return Target(bots / bot / "skills")
    if required:
        die("not in a git repo or under ~/.orca/bots/<bot>/; pass -o DIR")
    return None


def mirror_want(name):
    # Relative to .claude/skills: `..` is .claude, `../..` is the repo root.
    return os.path.join("..", "..", ".agents", "skills", name)


def check_mirror(target, name, force):
    link = target.mirror(name)
    if link is None or not (link.is_symlink() or link.exists()):
        return
    if link.is_symlink() and os.readlink(link) == mirror_want(name):
        return
    if not force:
        die(f"{link} exists; use --force")


def link_mirror(target, name):
    """(Re)create the mirror symlink atomically; caller ran check_mirror."""
    link = target.mirror(name)
    if link is None:
        return
    link.parent.mkdir(parents=True, exist_ok=True)
    if link.exists() and not link.is_symlink():
        remove_path(link)
    tmp = link.parent / f".{name}.tmp-{os.getpid()}"
    remove_path(tmp)
    os.symlink(mirror_want(name), tmp)
    os.replace(tmp, link)


# ---------- commands ----------


def publish(store, target, sname, dmi, force, replaces=()):
    """Stage a copy, then swap it in with the mirror; roll back on any failure.

    `replaces` are other installed dir names (renames) removed on success.
    """
    check_mirror(target, sname, force)
    target.dir.mkdir(parents=True, exist_ok=True)
    pid = os.getpid()
    stage = target.dir / f".{sname}.stage-{pid}"
    remove_path(stage)
    backups = {}
    old_links = {}
    try:
        copy_tree(store[sname]["path"], stage)
        if dmi:
            set_dmi(stage / "SKILL.md")
        for n in dict.fromkeys([sname, *replaces]):
            d = target.dir / n
            if d.exists() or d.is_symlink():
                bak = target.dir / f".{n}.bak-{pid}"
                remove_path(bak)
                os.rename(d, bak)
                backups[n] = bak
        os.rename(stage, target.dir / sname)
        for n in replaces:
            if n != sname:
                ol = target.mirror(n)
                if ol is not None and ol.is_symlink():
                    old_links[n] = os.readlink(ol)
                    ol.unlink()
        link_mirror(target, sname)
    except BaseException:
        remove_path(stage)
        remove_path(target.dir / sname)
        for n, bak in backups.items():
            os.rename(bak, target.dir / n)
        for n, dest in old_links.items():
            ol = target.mirror(n)
            if not ol.is_symlink():
                os.symlink(dest, ol)
        raise
    for bak in backups.values():
        remove_path(bak)


def is_installed(store, target, sname):
    names = {sname, *store[sname]["previous-names"]}
    return any((target.dir / n).exists() for n in names)


def cmd_install(args):
    store = load_store()
    target = resolve_target(args.output)
    for name in args.names:
        sname = lookup_request(store, name)
        if args.missing and is_installed(store, target, sname):
            print(f"skip {sname} (already installed)")
            continue
        dest = target.dir / sname
        if (dest.exists() or dest.is_symlink()) and not args.force:
            die(f"{dest} exists; use --force")
        publish(store, target, sname, args.dmi, args.force)
        print(f"installed {sname} -> {dest}")


def installed_names(target):
    if not target.dir.is_dir():
        return []
    return sorted(p.name for p in target.dir.iterdir() if p.is_dir() and not p.name.startswith(".") and (p / "SKILL.md").exists())


def cmd_update(args):
    store = load_store()
    target = resolve_target(args.output)
    if args.name:
        sname = lookup_request(store, args.name)
        candidates = [n for n in installed_names(target) if resolve_installed(store, n) == sname]
        if not candidates:
            die(f"{sname} is not installed in {target.dir}")
        pairs = [(c, sname) for c in candidates]
    else:
        pairs = [
            (n, resolve_installed(store, n))
            for n in installed_names(target)
            if resolve_installed(store, n)
        ]
    if not pairs:
        print("nothing to update")
        return
    for old, sname in pairs:
        dmi = read_dmi(target.dir / old / "SKILL.md")
        replaces = [old] if old != sname else []
        publish(store, target, sname, dmi, True, replaces)
        suffix = f" (was {old})" if old != sname else ""
        print(f"updated {sname}{suffix}")


def tree_files(root):
    return {
        str(Path(r, f).relative_to(root))
        for r, _, fs in os.walk(root, followlinks=True)
        for f in fs
    }


def read_for_diff(path, is_skill_md):
    try:
        text = path.read_text()
    except UnicodeDecodeError:
        return None
    return strip_dmi(text) if is_skill_md else text


def diff_one(store, installed_name, sname, target):
    inst = target.dir / installed_name
    src = store[sname]["path"]
    differs = False
    for rel in sorted(tree_files(inst) | tree_files(src)):
        a, b = inst / rel, src / rel
        label_a = f"installed/{installed_name}/{rel}"
        label_b = f"store/{sname}/{rel}"
        if not a.exists():
            print(f"only in store: {label_b}")
            differs = True
        elif not b.exists():
            print(f"only installed: {label_a}")
            differs = True
        else:
            is_md = rel == "SKILL.md"
            ta, tb = read_for_diff(a, is_md), read_for_diff(b, is_md)
            if ta is None or tb is None:
                if a.read_bytes() != b.read_bytes():
                    print(f"binary files differ: {rel}")
                    differs = True
            elif ta != tb:
                differs = True
                sys.stdout.writelines(
                    difflib.unified_diff(
                        ta.splitlines(True), tb.splitlines(True), label_a, label_b
                    )
                )
    if installed_name != sname:
        print(f"note: {installed_name} renamed to {sname} in store")
        differs = True
    return differs


def cmd_diff(args):
    store = load_store()
    target = resolve_target(args.output)
    if args.name:
        sname = lookup_request(store, args.name)
        names = [n for n in installed_names(target) if resolve_installed(store, n) == sname]
        if not names:
            die(f"{sname} is not installed in {target.dir}")
    else:
        names = [n for n in installed_names(target) if resolve_installed(store, n)]
    any_diff = False
    for n in names:
        any_diff |= diff_one(store, n, resolve_installed(store, n), target)
    sys.exit(1 if any_diff else 0)


def cmd_remove(args):
    store = load_store()
    target = resolve_target(args.output)
    for name in args.names:
        sname = resolve_installed(store, name) or name
        found = [
            n
            for n in {name, sname, *store.get(sname, {}).get("previous-names", [])}
            if (target.dir / n).exists()
        ]
        if not found:
            die(f"{name} is not installed in {target.dir}")
        for n in found:
            remove_path(target.dir / n)
            link = target.mirror(n)
            if link is not None and link.is_symlink():
                link.unlink()
            print(f"removed {n}")


def cmd_list(args):
    store = load_store()
    target = resolve_target(args.output, required=False)
    inst = {}
    if target:
        for n in installed_names(target):
            inst[n] = resolve_installed(store, n)
    print("store:")
    for name in sorted(store):
        ent = store[name]
        marks = [n for n, s in inst.items() if s == name]
        flag = " [installed]" if marks else ""
        prev = f" (previously: {', '.join(ent['previous-names'])})" if ent["previous-names"] else ""
        print(f"  {name}{flag}{prev}")
    if target:
        print(f"installed in {target.dir}:")
        for n in installed_names(target):
            s = inst[n]
            dmi = " dmi" if read_dmi(target.dir / n / "SKILL.md") else ""
            note = "" if s == n else f" (store name: {s})" if s else " (not in store)"
            print(f"  {n}{dmi}{note}")


def main():
    p = argparse.ArgumentParser(prog="agent-skills", description=__doc__.splitlines()[0])
    sub = p.add_subparsers(dest="cmd", required=True)

    def add(names, fn, help_):
        sp = sub.add_parser(names[0], aliases=names[1:], help=help_)
        sp.add_argument("-o", "--output", help="target skills dir (copy only, no .claude mirror)")
        sp.set_defaults(fn=fn)
        return sp

    sp = add(["install", "i"], cmd_install, "copy skills from the store")
    sp.add_argument("names", nargs="+")
    sp.add_argument("--force", action="store_true", help="overwrite existing")
    sp.add_argument("--dmi", action="store_true", help="set disable-model-invocation on the copy")
    sp.add_argument("--missing", action="store_true", help="skip skills already installed (incl. under a previous name)")

    sp = add(["remove", "rm"], cmd_remove, "delete installed skills")
    sp.add_argument("names", nargs="+")

    sp = add(["update", "u"], cmd_update, "re-copy installed skills from the store")
    sp.add_argument("name", nargs="?")

    sp = add(["diff"], cmd_diff, "diff installed skills vs store (exit 1 if different)")
    sp.add_argument("name", nargs="?")

    add(["list", "ls"], cmd_list, "show store inventory and installed skills")

    args = p.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
