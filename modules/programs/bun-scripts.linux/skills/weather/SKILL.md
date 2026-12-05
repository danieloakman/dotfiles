---
name: weather
description: Get daily or hourly forecasts via the weather CLI (Open-Meteo; no API key).
disable-model-invocation: true
---

# weather

`weather` is on PATH (Nix `bun-scripts`). Open-Meteo forecast; no key required.

## Rules

- Prefer **`--json`** for agent use.
- Pass a place name, or both `--lat` / `--lon` (not mixed with a name).
- Default: daily, 7 days. `-H` / `--hourly` defaults to 2 days unless `-d` is set. `-d` is 1–16.

## Commands

```bash
weather Sydney --json
weather "Newcastle NSW" -d 3 --json
weather Sydney -H --json                # 2 days of hours (-H / --hourly)
weather Sydney --hourly -d 1 --json
weather --lat -34.42 --lon 150.89 -d 5 --json
```

## Output notes

- Daily JSON: `days[]` with `date`, `tempMaxC`, `tempMinC`, `windMaxKmh`, `precipMm`.
- Hourly JSON: `hours[]` with `time`, `tempC`, `windKmh`, `precipMm`.
- Units are metric (°C, km/h, mm). Geocode picks the first Open-Meteo hit.
