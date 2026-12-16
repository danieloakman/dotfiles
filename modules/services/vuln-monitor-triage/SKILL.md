---
name: vuln-monitor-triage
description: >-
  Triage vuln-monitor feed hits and vulnix findings against this flake: pick
  not_affected, easy_fix (PR), or needs_review; emit a final JSON verdict.
  Timer-only skill (nix store path via $VULN_SKILL; not ~/.claude/skills).
  Use when the vuln-monitor timer launches cursor-agent, or when classifying
  whether a security advisory needs a Nix/dotfiles change on these hosts.
---

# vuln-monitor-triage

Triage the inbox JSON for **this flake** (hosts under `hosts/`, modules under
`modules/`). Finish with a single JSON verdict object as the last line of
stdout. The systemd wrapper parses that line and decides Telegram / PR follow-up.

## Inputs (environment)

| Var | Meaning |
| --- | --- |
| `VULN_INBOX` | Path to inbox JSON (required) |
| `VULN_KIND` | `feeds` or `vulnix` |
| `VULN_HOST` | Short hostname that raised the alert (usually `mara`) |
| `VULN_SKILL` | Store path of this skill dir (Read `$VULN_SKILL/SKILL.md`) |
| `VULN_WORKTREE` | Isolated git worktree (detached at `origin/main` for triage) |
| `VULN_BRANCH` | Branch name to create **only** for an `easy_fix` PR |
| `VULN_REPO` | Interactive checkout path (read reference only; never commit here) |
| `VULN_NIXPKGS` | Pinned nixpkgs date and short rev the hosts build from (`YYYY-MM-DD (abc1234)`) |

Read the inbox once. Shape:

```json
{
  "kind": "feeds",
  "host": "mara",
  "items": [
    {
      "key": "oss-security:…",
      "source": "oss-security",
      "title": "…",
      "link": "https://…"
    }
  ]
}
```

Vulnix items use `key`, `pname`, `name`, `cve`, `score` instead of
`source`/`title`/`link` (NVD URL is derived from `cve`).

Host policy and known safe defaults: [reference.md](reference.md).

## Host-aware checks (vulnix items)

Every vulnix item must be tied to **hosts actually defined in this flake**
(NixOS `mara`, `akatosh`, `azura`; `installer` is the live ISO, ignore it;
darwin `boethiah` cannot be evaluated on linux, say so rather than guess).

The wrapper already ran a deterministic prefilter before you. Items whose
flagged version is outside every NVD range were auto-ignored and **are not in
your inbox**. Items not found in the flake host evals are *kept* (the live system
may differ from `origin/main`): confirm them yourself. Each remaining item carries
`prefilter` evidence: `hosts` (hosts whose derivation closure holds that exact
`name`), `version`, `range`, `reason`, `description`, `desc_hint` (advisory prose suggesting a fix; a hint, verify it), `other_versions`. The
inbox also has `nixpkgs`, `hosts_checked`, `hosts_unchecked` and `closure_note`
(the derivation closure is a superset of the runtime closure).

For each remaining item decide `affected` or `not_affected`, checking in order:

1. **Closure is runtime, not build-only.** For each listed host, is the package
   a runtime dependency? Evaluate only, never build a host other than mara:
   - `drv=$(nix eval --raw ".#nixosConfigurations.<host>.config.system.build.toplevel.drvPath")`
   - `nix-store -q --tree "$drv"` or `nix why-depends --derivation "$drv" <pkg drv>` to see the path.
   - Build-only (compilers, bootstrap, test inputs) means `not_affected` for that host.
2. **Version vs range.** Compare the pinned version (`prefilter.version`) with
   the advisory's affected range. The NVD `cpe` data lags the prose; trust the
   description when they disagree ("9.x before 9.0.2" fixes 9.0.2 even if the
   cpe says `<= 9.0.2`).
3. **Patched or backported by nixpkgs.** nixpkgs often fixes without a version
   bump. Use the pinned date (`VULN_NIXPKGS`) to judge:
   - `NP=$(nix eval --raw ".#nixosConfigurations.mara.pkgs.path")`, then
     `grep -rl "<CVE-ID>" "$NP/pkgs/<path of the package>"` (patch file names
     usually carry the CVE id) and read the package's `patches`.
   - `nix eval --json ".#nixosConfigurations.mara.pkgs.<attr>.patches" --apply 'map toString'`
     and `nix eval --json ".#nixosConfigurations.mara.pkgs.<attr>.meta" --apply 'm: m.knownVulnerabilities or []'`.
   - Fixed upstream release newer than the pin date or version means still affected.
4. **Build config / platform.** Code paths gated by features this build lacks
   (videotoolbox, qsv, vulkan or v4l2 encoders not enabled in the package, 32-bit
   only bugs on x86_64) are `not_affected`; say which flag or platform.

Put the call for **every** item in `items` with `status` (`affected` or
`not_affected`), `hosts` (hosts truly affected, `[]` if none) and a one-line
`reason`. The wrapper auto-ignores every item you explicitly mark `not_affected` (missing or invalid `status` is treated
as affected) and alerts on the rest, adding hosts and the nixpkgs pin date to the alert.
If every item is `not_affected`, the verdict is `not_affected`.

## Verdicts

Exactly one of:

| `verdict` | When | Side effects |
| --- | --- | --- |
| `not_affected` | This flake/host is clearly not exposed; no config change needed | None |
| `easy_fix` | Small, local, reversible Nix/dotfiles change closes or hardens the issue | Commit + `gh pr create` **in `$VULN_WORKTREE` only** |
| `needs_review` | Affected or unclear; fix is large, risky, or needs human judgement | None |

**Easy fix bar:** flip a known option, pin/bump an already-packaged version in
this flake, or add a justified `ignore-cves` / whitelist entry when the finding
is a false positive *for this flake*. Not easy: kernel/ABI upgrades, multi-host
redesign, new secrets, anything that needs more than `just check-host` to
validate, speculative dependency rewrites.

When several items arrive together: pick the **strictest** overall verdict
(`needs_review` > `easy_fix` > `not_affected`). Per-item notes go in `items`.

## Workflow

1. Read `$VULN_INBOX`. Open each item’s link (or NVD page) enough to understand
   the condition of exploitation.
2. Map conditions onto this flake: search `hosts/`, `modules/services/ssh.nix`,
   package pins, and [reference.md](reference.md). Prefer evidence from the
   repo over guesses.
3. Choose the overall `verdict`.
4. If `easy_fix`:
   - Work only in `$VULN_WORKTREE`. Leave `$VULN_REPO` untouched.
   - Create the PR branch from the current detached `origin/main`:
     `git checkout -B "$VULN_BRANCH"`. Do **not** create a branch for
     `not_affected` / `needs_review`.
   - Apply the minimal change. Run `just check-host` when the change is Nix
     eval–relevant; if check fails, stop and switch to `needs_review` (no PR).
   - Commit with a concise why-focused message. Push and
     `gh pr create` (body = summary + item links). Set `pr_url` to the PR URL.
   - If `gh` / push fails after a good local commit: set `verdict` to
     `needs_review`, put the intended diff summary in `summary`, leave
     `pr_url` null.
5. Print the JSON object as the **final line** of stdout (no fence).

## Output schema

```json
{
  "verdict": "needs_review",
  "summary": "one short paragraph",
  "affected_hosts": ["mara"],
  "pr_url": null,
  "items": [
    { "key": "ffmpeg:CVE-2026-125229", "status": "affected", "hosts": ["mara"], "reason": "libavcodec huffyuv encoder, enabled in build" },
    { "key": "ffmpeg:CVE-2026-125212", "status": "not_affected", "hosts": [], "reason": "videotoolbox encoder is macOS only" }
  ]
}
```

- `not_affected`: `affected_hosts` may be `[]`; `pr_url` null. Every item `not_affected`.
- `easy_fix`: `pr_url` must be a real HTTPS PR URL.
- `needs_review`: `pr_url` null; `summary` must say what a human should check.

## GitHub issues from alerts

Issues filed by **Create GH Issue** start with the `needs-triage` label. Write
the triage plan in the issue **body**. Remove `needs-triage` once that plan is
complete.

## Guardrails

- Commit and push only inside `$VULN_WORKTREE`.
- Create a git branch only for `easy_fix` (use `$VULN_BRANCH`); triage stays detached.
- Do not run `just switch` / `nh os switch` / reboot.
- Do not edit sops secrets or `/run/secrets`.
- Do not force-push or amend remote history.
- Keep `summary` short enough for Telegram (~500 chars).
