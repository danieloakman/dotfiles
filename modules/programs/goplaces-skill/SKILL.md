---
name: goplaces
description: >-
  Search, nearby, autocomplete, resolve, details, directions, route, or photo
  via the goplaces CLI (Google Places + Routes).
disable-model-invocation: true
---

# goplaces

`goplaces` is on PATH (Nix `my.programs.goplaces`); API key is injected. Prefer **`--json`**.

## Commands

```bash
goplaces search "coffee Sydney" --json --limit 5
goplaces search "pharmacy" --lat -33.87 --lng 151.21 --radius-m 1500 --open-now --json
goplaces nearby --lat -33.87 --lng 151.21 --radius-m 800 --type cafe --json
goplaces autocomplete "opera hou" --lat -33.86 --lng 151.21 --json
goplaces resolve "Wollongong NSW" --json
goplaces details <place_id> --json [--reviews] [--photos]
goplaces directions --from "Sydney Opera House" --to "Central Station" --mode walk --json
goplaces directions --from-place-id ID --to-place-id ID --mode drive --compare transit --json
goplaces route "coffee" --from A --to B --mode DRIVE --json
goplaces photo places/.../photos/... --max-width 800 --json
```

## Notes

- Never pass `--api-key`; the wrapper sets `GOOGLE_PLACES_API_KEY`.
- Take `place_id` from `search` / `nearby` / `resolve` / `autocomplete` — do not invent ids.
- `nearby` requires `--lat`, `--lng`, and `--radius-m`. `route` needs `--from` and `--to`.
- Global: `--json`, `--timeout`, `--no-color`. Per-command flags: run `goplaces <cmd> --help`.
