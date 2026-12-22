---
name: agent-skills
description: >-
  Install, list, or update project/bot skills with the agent-skills CLI (store
  vs global). agent-skills install/ls/update, store skills, .agents/skills.
  Only install/update/remove when Daniel has given permission.
---

# agent-skills CLI

Install and manage **store** skills into a project or Orca bot. The CLI is the
only way to get non-global skills onto an agent's disk.

## Permission (hard)

Never `install`, `update`, or `remove` a skill unless Daniel **explicitly**
asked for or approved that skill and target in this conversation (or has
standing permission for that item).

If a task would benefit from a store skill: propose the install and wait. Do
not run `install` first. Prefer `agent-skills ls` first so the proposal names
what is already installed vs available.

## Platform

`agent-skills` ships only on Linux (bun-scripts). On Darwin: say the CLI is
unavailable and stop — do not invent an install path.

## Globals vs store

- **Global skills** (`my.programs.agents.global-skills`) are linked into
  `~/.claude/skills` for every agent. Do not reinstall those with this CLI.
- **Everything else** in the store stays off disk until
  `agent-skills install` (or a bot's declared `bot-skills` on HM activation).

## Commands

```bash
agent-skills install|i <name...>   # copy from store
agent-skills remove|rm <name...>   # delete install (+ .claude mirror)
agent-skills update|u|up [name...] # re-copy installed from store (all if none named)
agent-skills diff [name]           # installed vs store; exit 1 if different
agent-skills list|ls               # store inventory ([global] = HM-linked) + installed at target
```

Flags:

- `-o` / `--output <dir>`: target skills dir (copy only; no `.claude` mirror)
- `-g` / `--global`: user-level install: copy in `~/.agents/skills` + symlink mirror in `~/.claude/skills` (same layout as project installs); all commands act on both; `ls`/`remove` also show/delete old real-dir copies in `~/.claude/skills`; not with `-o`. Verified: Claude Code reads `~/.claude/skills`, Pi reads `~/.agents/skills`; other agents' dirs unverified. Install globally only with Daniel's explicit approval.
- `-i` / `--interactive` (install, update): multiselect picker (install omits global skills; needs a TTY; default none selected; cancel or Enter with none selected is a no-op). Not with names, `--force` or `--missing`.
  - install: lists store skills not yet installed (previous names count as installed)
  - update: lists installed skills that differ from the store or were renamed; rows show `changed` / `renamed was <old>` and a trailing `dmi` if the installed copy has DMI
- `--dmi`: set `disable-model-invocation` on every skill touched (install or update)
- `--no-dmi`: install leaves DMI off; update clears DMI on every skill touched
- update with neither `--dmi` nor `--no-dmi` preserves each skill's existing DMI; install defaults to no DMI. `--dmi` with `--no-dmi` is an error
- `--force` (install only): overwrite an existing install
- `--missing` (install only): skip skills already installed (including previous names)

## Target auto-detect

| Context | Default target |
| --- | --- |
| Inside a git repo | `.agents/skills` (+ mirrors each name into `.claude/skills/<name>`) |
| Under `~/.orca/bots/<bot>/` | `<bot>/skills/` |
| Otherwise | `-o` is required |

Default project install mirrors into `.claude/skills` so Cursor/Claude see the
skill. With `-o`, there is no mirror.

## Typical flow

1. `agent-skills ls` — see store + what is already installed here.
2. If a missing store skill would help: propose name + target; wait for Daniel.
3. After approval: `agent-skills install <name>` (add `--dmi` / `--force` /
   `--missing` only when the ask calls for them).
4. Refresh: `agent-skills update <name...>` (keeps DMI unless `--dmi` / `--no-dmi`);
   in a terminal, `-i` on `install` / `update` picks from a list.
