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
agent-skills install|i <name...>   # copy from store (-g: link)
agent-skills remove|rm <name...>   # delete install (+ .claude mirror); store skills only
agent-skills update|u|up [name...] # re-copy installed from store (all if none named); -g: no-op
agent-skills diff [name]           # installed vs store; exit 1 on any difference
agent-skills list|ls               # store inventory ([global] = HM-linked) + installed at target
```

Flags:

- `-o` / `--output <dir>`: target skills dir (copy only; no `.claude` mirror)
- `-g` / `--global`: install for every agent: see [Global installs](#global-installs--g). Not with `-o`, `--dmi` or `--no-dmi`. Install globally only with Daniel's explicit approval.
- `-i` / `--interactive` (install, project update): multiselect picker (install omits global skills; needs a TTY; default none selected; cancel or Enter with none selected is a no-op). Not with names, `--force` or `--missing`.
  - install: lists store skills not yet installed (previous names count as installed)
  - update: lists installed skills that differ from the store or were renamed; rows show `changed` / `renamed was <old>` and a trailing `dmi` if the installed copy has DMI
- `--dmi` / `--no-dmi`: set / clear `disable-model-invocation` on every skill touched. Without either, install uses the store frontmatter's setting and update keeps each installed copy's. Both together is an error.
- `--force`: install overwrites an existing copy (backed up to `.<name>.bak-<pid>`, restored on failure); remove also deletes names the store does not know. Never replaces or removes foreign symlinks.
- `--missing` (install only): skip skills already installed (including previous names)
- `-n` / `--dry-run`: print what would change, write nothing

Install validates every name first: one unknown or blocked name means nothing is written. A renamed store skill (`previous-names`) is replaced in one step by `update` (or `install --force`), printing `renamed <old> -> <new>`.

## Target auto-detect

- `-g`: `~/.agents/skills` (links) + `~/.claude/skills` mirror links
- Inside a git repo or worktree: that checkout's root `.agents/skills` (copies) + `.claude/skills/<name>` symlink mirror
- Under `~/.orca/bots/<bot>/`: `<bot>/skills/` (copies)
- Otherwise: error; pass `-o` or `-g`

Project and bot installs are committed copies. With `-o`, there is no mirror.

## Global installs (-g)

- `~/.agents/skills/<name>` -> `~/.local/share/agent-skills/store/<name>` (Home Manager link to the store copy, so links survive GC and follow each switch).
- `~/.claude/skills/<name>` -> `../../.agents/skills/<name>`.
- `update -g` is a no-op ("links follow the store"); it only re-links broken or missing links and converts a `~/.claude/skills/<name>` real dir to a link (identical: silently; differing: `--force`). `diff -g` exits 1 on broken or missing links (including names gone from the store) and on a mirror that is a real dir or foreign symlink. `remove -g --force <name>` deletes links for names gone from the store.
- A failed `--force` convert restores every backed-up dir and removes the new links.
- The sandboxed agents (`claude-sandboxed`, `cursor-agent-sandboxed`) bind `~/.agents/skills` and the HM farm read-only, so `-g` links resolve inside them.
- `ls -g` labels each entry `link`, `copy (legacy)` or `broken`. A legacy copy identical to the store is converted to a link silently by `install -g`; a differing one needs `--force`.
- Foreign symlinks (pointing anywhere else) are never touched.
- HM `global-skills` are refused with `-g` (HM already links them); they can still be installed as project copies.
- DMI cannot be set per global install (a link has no copy to edit): set it in the store frontmatter, or use a project install.

Agents reading the global dirs:

- Verified (docs or binary): Claude Code (`~/.claude/skills`), Pi (`~/.agents/skills`), Cursor CLI, OpenCode and Grok (each reads both `~/.agents/skills` and `~/.claude/skills`).
- Unverified: Codex, Gemini, Copilot.

## Typical flow

1. `agent-skills ls` — see store + what is already installed here.
2. If a missing store skill would help: propose name + target; wait for Daniel.
3. After approval: `agent-skills install <name>` (add `--dmi` / `--force` /
   `--missing` only when the ask calls for them).
4. Refresh: `agent-skills update <name...>` (keeps DMI unless `--dmi` / `--no-dmi`);
   in a terminal, `-i` on `install` / `update` picks from a list.
