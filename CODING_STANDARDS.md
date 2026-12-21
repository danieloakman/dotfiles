# Coding standards

Applied by authors and reviewers. Mechanical rules are enforced by `just check-fast` / CI; the rest is judgement. See `AGENTS.md` for checks and the Definition of Done.

## Comments

- Concise. Only comment code you add or change.
- Comment the non-obvious why, not what the next line does.

## Nix modules

- Optional modules: `options.my.<path>` then `cfg = config.my.<path>` then `config = lib.mkIf cfg.enable { ... }`. Always-on files without `my.*` options are fine.
- Aggregators (`my.profiles.*`, bundles) set child `enable`s with `lib.mkDefault` so a host can override with a plain `enable = false`.
- New files must be `git add`ed before evaluating; nix ignores untracked files.
- Format with `nixpkgs-fmt`, lint with `statix` (`just fmt`, `just lint`).

## Skills

- `SKILL.md` frontmatter needs `name` and `description`. Description max 400 chars: it is always-on context, so put trigger cues first and details in the body. Enforced by `just check-skills`.
- Skill and agent docs: see the `writing-for-agents` skill.

## CLIs

- Small CLIs are Bun/TypeScript in `modules/programs/bun-scripts.linux` (see `AGENTS.md` language policy). No new Python CLIs.

## Commits and PRs

- Logical changesets, first line under 72 chars, present tense, no prefixes or ticket numbers.
- No AI attribution in commits or PR text.
