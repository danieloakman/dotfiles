---
name: agent-pass
description: >-
  Use secrets from Daniel's pass store without printing them. Use instead of
  `pass show` whenever a command needs a secret: agent-pass env/stdin/gh-secret/ls/has.
---

# agent-pass

Wrapper around `pass` that never prints a secret. Use it instead of `pass show <entry>` so the value stays out of your output and transcript.

## Commands

```bash
agent-pass ls [prefix]                              # entry names only
agent-pass has <entry>                              # exit 0 if exists, prints nothing
agent-pass env VAR=entry [VAR=entry ...] -- cmd args  # secret in cmd's environment
agent-pass stdin <entry> -- cmd args                # secret on cmd's stdin
agent-pass gh-secret set <NAME> <entry> [-R owner/repo]  # pipe into `gh secret set`
```

There is no `show` and no `--reveal`. Never put a secret in argv.

## Stores

- Default: global store (`~/repos/personal/pwd-store`), or `PASSWORD_STORE_DIR` if the caller set it.
- `--store global|local` picks explicitly and beats `PASSWORD_STORE_DIR`. `local` is `~/.password-store`.
- `passgl` is a zsh alias (`pass git pull`), not a store; `--store passgl` means global. Do not guess store dirs.
- Plain `pass` on PATH defaults to the global store too, but do not use `pass show` for secrets.

## Scrubbing

Child stdout/stderr is buffered and each secret value is replaced with `***`. Best effort only: it misses encoded (base64, URL), partial, transformed or split values. Do not run commands that transform and print a secret (`echo $TOK | base64`). This is a guardrail, not a security boundary.

## Examples

```bash
agent-pass env CLOUDFLARE_API_TOKEN=api_keys/personal/cloudflare -- wrangler deploy
agent-pass stdin api_keys/personal/registry -- docker login -u me --password-stdin ghcr.io
agent-pass gh-secret set RESEND_API_KEY api_keys/personal/together_resend -R owner/repo
```
