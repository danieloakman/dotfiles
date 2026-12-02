---
name: gtasks-api
description: >-
  List, search, add, edit, complete, move, and delete Google Tasks via the
  gtasks-api CLI (token-efficient). Prefer this over the gws skill for all
  Tasks work. Use gws only for operations it does not cover.
---

# gtasks-api

`gtasks-api` is on PATH (Nix `bun-scripts`), wrapping `gws tasks`. Prefer it over raw `gws tasks ...` (verbose etag/selfLink payloads).

## Hard rules for agents

- Always pass **`-j`** (compact JSON, empty fields dropped).
- Start with `list -j` (open tasks, default list). Do **not** use `--all` / `--completed` / `--all-lists` unless needed.
- Notes are truncated at 4k chars (`truncated: true`); use `-F` only when you must read the rest.
- `delete`, `clear-completed`, `lists delete` need `--yes`. Only pass it after the user explicitly asked for that deletion.
- Never guess task ids; take them from `list` / `search` output.
- Dates are date only. Tasks API cannot store due time (verified: `due` time component truncated to date 00:00Z). `--time HH:MM` (24h, needs `--due` on `add`) works around it by appending ` @ HH:MM` to the title; `edit --time` needs an existing or new due date and replaces any suffix; `edit --clear-time` removes it; `edit --title` and no `--time` keeps the existing suffix; `edit --clear-due` drops it. It is only text: no reminder fires. For a real alert offer a Calendar event via **gcal-api**; do not create one unasked. Relative dates (`today`, `tomorrow`, `+Nd`) use `--tz <IANA>`, else the `TZ` env var, else the system zone. An invalid `--tz` errors; an invalid `TZ` env value falls back to the system zone.
- For anything not covered here (e.g. raw API fields, assigned tasks) load the **gws** skill.

## Lists

`<list>` / `--list` / `-l` accepts a list id or a case-insensitive title (exact, then substring). Ambiguous titles error with candidates. Default `@default`. `lists rename` / `lists delete` / `clear-completed` require an exact id or full title (no substring, no `@default`). Quote multi-word list refs: `lists rename "Home Shopping" Shopping`. `--all-lists` cannot be combined with a list (`-l` or positional).

```bash
gtasks-api lists -j
gtasks-api lists create "Groceries"
gtasks-api lists rename Groceries "Shopping"
gtasks-api lists delete Shopping --yes
```

## Read

```bash
gtasks-api list -j                         # open tasks, @default, subtasks nested in "sub"
gtasks-api list Shopping -j -m 20
gtasks-api list --due-before +7d -j        # exclusive; --due-after inclusive
gtasks-api list --all-lists -j             # adds "list" title to each task
gtasks-api list --completed -j             # completed only; --all = open + completed
gtasks-api get <id> -l Shopping -j
gtasks-api search rent -j                  # title + notes, open only
gtasks-api search rent --all-lists --all -j
```

Output: `{ tasks: [{ id, title, status: open|done, due?, notes?, truncated?, parent?, list?, sub? }], more? }`. `more: true` means `--max` (default 50) cut the result. Without `-j`: one line per task, `[ ] id due title`, subtasks indented, ` (list)` suffix with `--all-lists`. In `list`, `parent` appears only when the parent is not in the result set; `search` never nests, so subtasks always carry `parent`. `add`/`edit` output is never truncated.

## Write

```bash
gtasks-api add "Pay rent" --due +3d -l Home --notes "ref 123" -j
gtasks-api add "Subtask" --parent <id> -j
gtasks-api add "Call dentist" --due tomorrow --time 09:30 -j   # title becomes "Call dentist @ 09:30"
gtasks-api edit <id> --time 14:00 -j   # --clear-time removes it
gtasks-api edit <id> --title "New" --due tomorrow -j
gtasks-api edit <id> --clear-due --clear-notes -j   # --clear-X with --X: the set value wins
gtasks-api done <id> -j        # undone <id> reopens
gtasks-api move <id> --parent <id> | --top | --after <id> | --to-list Home -j   # --top promotes a subtask to top level
gtasks-api delete <id> --yes
gtasks-api clear-completed --yes -l Home    # hides completed tasks
```

`--due`: `YYYY-MM-DD`, `today`, `tomorrow`, `+Nd`. Non-default list: add `-l <list>` to every task command (ids are per list).

## Typical agent flow

```bash
gtasks-api list -j -m 20
gtasks-api search invoice -j
gtasks-api add "Call dentist" --due +2d -j
gtasks-api done <id> -j
```
