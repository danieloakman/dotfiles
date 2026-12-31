# Agent notes

## Language policy for CLIs

- Small, focused CLIs: **Bun/TypeScript** in `modules/programs/bun-scripts.linux` (`src/<name>.ts`, `#! bun`, `meow`, register in `package.json` `bin`).
- Larger tools: their own GitHub repo, consumed as a flake input/package.
- Python only when a Python-ecosystem package forces it (build helpers like `set-skill-frontmatter.py` are the exception, not a pattern). Do not add new Python CLIs.
- `agent-skills` (skill store installer) is a bun-scripts CLI: `modules/programs/bun-scripts.linux/src/agent-skills.ts`, wrapped with the manifest in `modules/programs/agents/skill-store.nix`. Only that wrapper is on PATH (the raw bin is in bun-scripts `libexec`). bun-scripts is linux-only, so Darwin hosts have no `agent-skills` CLI.

## Shared job slots

NixOS hosts have `chrome-slot <cmd>` (browser runs) and `heavy-slot <cmd>` (builds, tests, evals) on PATH: 2 slots each, waits for a free one. Wrap such commands in them. When a command needs both, put `heavy-slot` outermost (avoids deadlock). Source: `modules/programs/job-slots/`; test: `just test-job-slots`.

## Layout pointers

- Read README "Development or making changes" and "Notes" before editing. Style rules: `CODING_STANDARDS.md`.
- `modules/` is auto-imported by `import-tree`: no import lists, just add a file. `*.linux` / `*.darwin` in a name restricts it to that platform; `*/_*.nix` is skipped.
- `git add` new files before evaluating. Nix ignores untracked files, so an eval before `git add` gives a false green or "path not found".
- Which host to evaluate: the host(s) that enable the module (`hosts/<name>.nix`). `.linux` modules affect akatosh, azura, mara, installer; darwin is boethiah. Skip `installer` unless `hosts/installer.nix` or a shared base changed.
- `just check-host` defaults to `$(hostname)`; name the host explicitly.
- Cost: ~50-85s per host eval.

## Checks

CI evaluates every host and calls `just` recipes (`just ci` runs the same set locally; the workflow does not re-list steps).

- No dev shell at the repo root: skip `direnv allow` / `direnv exec`. `just`, `nix`, `statix`, `nixpkgs-fmt` are on PATH. TS work: `direnv exec modules/programs/bun-scripts.linux <cmd>`.
- Pick by change (reviewers: run these, do not build closures):
  - Docs / skills only: `just fmt-check lint check-skills`.
  - Shell script or wrapper: `just check-fast [host]`.
  - Module change: `just check-host <host that enables it>`.
- `just check-fast [host]` = fmt-check + lint + `bash -n`/shellcheck (errors) on tracked `*.sh` + skill description check + eval of one host (default `mara`).
- Skill descriptions: `just check-skills` (name + description, max 400 chars per tracked `SKILL.md`).
- Flake-wide / multi-host: `just check`.
- Grok Build package, sandbox or headless consumers: `just check-grok test-telegram-bots` (offline).
- bun-scripts changes: `just check-ts` (prettier + `bun test`, skips the live-API `ai.test.ts`).
- Full CI parity: `just ci`.

`just check-host` only evaluates the Nix config. It does **not** prove a service works at runtime.

Required branch-protection checks are `lint` and `nix-linux (*)`. `nix-darwin` and `No AI attribution` are advisory (not required) unless Daniel requires them later.

## Definition of Done

### Before review (CI, hosts stated, label)

A PR must show the following before review starts. Task specs' "Done means" should name the command from Checks (e.g. `just check-host mara`), not free text. Reviewers tick each line.

- CI green: `lint`, `bun-scripts`, `nix-linux (*)`. `nix-darwin` and `No AI attribution` should also pass but are advisory.
- Nix/host changes: the PR states which host(s) were evaluated or built. Do not build hosts the change does not touch unless asked.
- Label `human review needed` only for: secrets, auth, firewall or payments; boot, kernel or other changes that can break a running service or host; destructive or irreversible changes (data migrations, deletions, prod deploy config); or a concrete question for Daniel. Not for docs, skill text, wrapper edits or ordinary module changes: a rebuild alone is not a trigger. This is the single definition; other docs point here.
- Do not run `just switch`, `just boot`, `just test`, or `nixos-rebuild` yourself.
- Merging: `main` has required checks, so use `gh pr merge N --squash --auto --delete-branch` (`--admin` fails).

### After switch (live checks, done by Pax via host-rebuild)

Not a PR-review item (reviewers mark n/a, post-merge). See [After a NixOS rebuild](#after-a-nixos-rebuild).

### Headroom version

After changing the version in `modules/services/headroom/_package.nix` or the unit env in `headroom.linux.nix`, run `just check-headroom-auto-mode` (not in CI: downloads the PyPI package).

## After a NixOS rebuild

When a change affects systemd units, ports, env vars, `home.file` / agent skills, or service wiring, treat the work as incomplete until it has been verified **after** `just switch` (or equivalent `nh os switch`) on the target host.

Verify the live system, not only the evaluation. Typical checks:

- `systemctl is-active` / `systemctl status` for the units you touched
- `systemctl is-active home-manager-<user>.service` when the change touches Home Manager (`home.file`, skills, HM programs)
- `journalctl -u <unit>` (system) or `journalctl --user -u <unit>` — many home-manager services are user units
- `systemctl show <unit> -p Environment` or `systemctl cat` for expected env
- `ss -tlnp` (or similar) that the intended bind address/port is listening — and that nothing else owns that port
- A real request against the service (`curl` health/API, drop a sample file into a consume dir, etc.)

Port/endpoint collisions and silent unit failures only show up this way; eval alone will look fine.

### Home Manager skill links

Declare skills via `my.programs.agents.skill-dirs` / `skills` / `store` / `skill-defs` (all land in the agent-skills store). Only `my.programs.agents.global-skills` (retro, grilling, writing-for-agents, handoff, agent-skills) are linked into `~/.claude/skills` (per-file symlinks); every other skill is installed per project or bot with `agent-skills install`, or linked for every agent with `agent-skills install -g` (`~/.agents/skills/<name>` -> HM farm `~/.local/share/agent-skills/store/<name>`, mirrored in `~/.claude/skills`). Do not hand-roll `home.file.".claude/skills/…"`.

If activation fails with `Read-only file system` while moving/linking under `~/.claude/skills/<name>`, that path is almost certainly a **whole-dir** store symlink left from an older install. Remove it (`rm` the directory symlink — not files inside the store), then re-switch.

## Gotchas

### Grok Build (`grok`, `cursor-agent`)

- nix-darwin is skipped for now: `my.programs.grok.enable` is set only in the Linux branch of `dev-workstation`, so boethiah gets no `grok` / `cursor-agent` CLI. The package keeps its darwin hash for later.
- Switch prerequisite: run `grok login` once per host (no browser: `grok login --device-code`), or set `XAI_API_KEY`. Paperless triage, vuln-monitor triage and the BrownFam free-form fallback say so and do not run grok without it.

### Nixpkgs pin / Rust system-lib carries

After a nixpkgs bump, if a Rust package fails with `AWS_LC_SYS_USE_SYSTEM`, missing `libzstd` / oniguruma / sqlite via pkg-config, or similar — treat it as a **system-lib carry**. `cargoSetupHook` forces those system libs; the first panic is rarely the full set. Look up the nixpkgs issue/PR (or master `package.nix`) for the complete `buildInputs` list before rebuilding. Local exemplar: `modules/programs/localsend.nix`.

### Claude Code version

`modules/programs/claude-code.nix` overlays `claude-code` from the `nixpkgs-unstable` tack pin (only that package; everything else uses the weekly `nixpkgs` pin). Bump manually: `tack update nixpkgs-unstable`, then `just check-host mara`. Drop the overlay once the weekly pin catches up.

`modules/programs/t3code.nix` also takes `t3code` from that pin (through `legacyPackages`, no overlay), so the same bump moves it. After a bump, `just check-host mara`.
