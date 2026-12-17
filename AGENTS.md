# Agent notes

## Language policy for CLIs

- Small, focused CLIs: **Bun/TypeScript** in `modules/programs/bun-scripts.linux` (`src/<name>.ts`, `#! bun`, `meow`, register in `package.json` `bin`).
- Larger tools: their own GitHub repo, consumed as a flake input/package.
- Python only when a Python-ecosystem package forces it (build helpers like `set-skill-frontmatter.py` are the exception, not a pattern). Do not add new Python CLIs.
- `agent-skills` (skill store installer) is a bun-scripts CLI: `modules/programs/bun-scripts.linux/src/agent-skills.ts`, wrapped with the manifest in `modules/programs/agents/skill-store.nix`. Only that wrapper is on PATH (the raw bin is in bun-scripts `libexec`). bun-scripts is linux-only, so Darwin hosts have no `agent-skills` CLI.

## Checks

CI evaluates every host. Run these locally before committing or opening a PR only for larger changes (multi-file, shared modules, flake inputs, or multi-host). Small changes rely on CI:

- Single-host changes: `just check-host`
- Flake-wide / multi-host changes: `just check`

`just check-host` only evaluates the Nix config. It does **not** prove a service works at runtime.

## Proof of Done

A PR must show the following before review starts. Reviewers tick each line; implementers confirm each before opening the PR.

- CI green: all required checks in the `CI` and `No AI attribution` workflows pass. Local commands are in [Checks](#checks).
- Nix/host changes: the PR states which host(s) were evaluated or built. Do not build hosts the change does not touch unless asked.
- Changes that need a rebuild (see [After a NixOS rebuild](#after-a-nixos-rebuild)) are labelled `human review needed`. Do not run `just switch`, `just boot`, `just test`, or `nixos-rebuild` yourself.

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

Declare skills via `my.programs.agents.skill-dirs` / `skills` / `store` / `skill-defs` (all land in the agent-skills store). Only `my.programs.agents.global-skills` (retro, grilling, writing-for-agents, handoff, agent-skills) are linked into `~/.claude/skills` (per-file symlinks); every other skill is installed per project or bot with `agent-skills install`. Do not hand-roll `home.file.".claude/skills/…"`.

If activation fails with `Read-only file system` while moving/linking under `~/.claude/skills/<name>`, that path is almost certainly a **whole-dir** store symlink left from an older install. Remove it (`rm` the directory symlink — not files inside the store), then re-switch.

## Gotchas

### Nixpkgs pin / Rust system-lib carries

After a nixpkgs bump, if a Rust package fails with `AWS_LC_SYS_USE_SYSTEM`, missing `libzstd` / oniguruma / sqlite via pkg-config, or similar — treat it as a **system-lib carry**. `cargoSetupHook` forces those system libs; the first panic is rarely the full set. Look up the nixpkgs issue/PR (or master `package.nix`) for the complete `buildInputs` list before rebuilding. Local exemplars: `modules/programs/t3code.nix`, `modules/programs/localsend.nix`.
