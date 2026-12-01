---
name: gcal-api
description: >-
  List, search, get, create, edit, delete, quick-add Google Calendar events and
  check free/busy via the gcal-api CLI (token-efficient). Prefer this over the
  gws skill for all Calendar work. Use gws only for operations it does not cover.
---

# gcal-api

`gcal-api` is on PATH (Nix `bun-scripts`), wrapping `gws calendar`. Prefer it over raw `gws calendar ...` (huge event payloads).

## Hard rules for agents

- Always pass **`-j`** (compact JSON, empty fields dropped).
- Start with `list --today -j` / `--week -j`. Default range is today + 6 days, 50 events. Do not use `--all-cals` unless needed.
- Never guess event ids; take them from `list` / `search`.
- `delete` needs `--yes`. Only pass it when the user explicitly asked for deletion.
- `add`/`quick` email attendees: pass `--no-notify` unless the user wants invites sent. `edit`/`delete` notify nobody unless `--notify`.
- Times are local (`--tz <IANA>`, else `$TZ`, else system zone). Dates: `YYYY-MM-DD`, `today`, `tomorrow`, `+Nd`, `-Nd`.
- Non-primary calendar: `-c <id|title>` on every command (ids are per calendar).
- Anything not covered (ACLs, settings, colors, creating calendars) -> load **gws** skill.

## Read

```bash
gcal-api calendars -j
gcal-api list --today -j                    # --tomorrow | --week | --from D --to D | -d N
gcal-api list --week --all-cals -j          # adds "cal" per event
gcal-api search dentist -j                  # next 365d; past: --from -30d --to today
gcal-api get <id> -j                        # adds desc, attendees (email:y|n|m|?), meet, repeat
gcal-api free --week -j                     # merged busy blocks
```

Output: `{ events: [{ id, title, start, end?, allDay?, loc?, cal?, rec? }], more? }`. `start`/`end` are local `YYYY-MM-DDTHH:MM`; all-day uses dates, `end` is the inclusive last day. `more: true` means `--max` (default 50) cut the result. `rec` = instance of a recurring event. Descriptions truncated at 2k chars (`truncated: true`); `-F` for all.

## Write

```bash
gcal-api add "Dentist" --start "tomorrow 14:00" --dur 45 --location "Main St" --no-notify -j
gcal-api add "Standup" --start "2026-12-07 09:30" --end 09:45 --repeat weekly --count 10 -j
gcal-api add "Holiday" --all-day --start 2026-12-24 --end 2026-12-26 -j
gcal-api add "Sync" --start "+1d 10:00" -a sam@x.com --reminder 10 --meet -j
gcal-api quick "Lunch with Sam tomorrow 12-1pm" -j
gcal-api edit <id> --title "New" --start "15:30" -j     # time-only keeps date and duration
gcal-api edit <id> -a new@x.com --remove-attendee old@x.com --clear-location -j
gcal-api delete <id> --yes
```

`add`/`edit` print the resulting event: check it. Recurrence: `--repeat daily|weekly|monthly|yearly` with `--count N` or `--until D`, or raw `--rrule`. Editing/deleting a recurring instance id affects only that instance.

## Typical agent flow

```bash
gcal-api list --today -j
gcal-api search "team sync" -j
gcal-api add "Call dentist" --start "tomorrow 09:00" --dur 15 -j
```
