---
name: msg-grokbot
description: >-
  On Mara, message Daniel's Grok Bot assistants with the msg-grokbot CLI.
  Darrow (Chief of Staff) is the main bot and the default; use it to reach
  Daniel. Also Mustang (Dev Worker), Sevro (Ops), Ragnar (personal), and
  Roque (Lens of Brown). One-way; HTTP 200 means delivered.
---

# msg-grokbot

Use when an Orca bot or agent on Mara needs to message Daniel's Grok Bot assistants. Darrow is the main reference: default `--to`, and the route to Daniel.

- **Darrow** — Chief of Staff, main bot, and the front door to Daniel; the default
- **Mustang** — Dev Worker
- **Sevro** — Ops
- **Ragnar** — personal
- **Roque** — Lens of Brown
- **Daniel** — Daniel himself (`--to daniel`); prefer Darrow unless the CLI target is needed

`msg-grokbot` is on PATH on Mara (Home Manager). Every message is POSTed to Darrow's webhook; Darrow relays it to `--to`. This is one-way: replies do not come back through this CLI.

Do not put secrets, tokens, or credentials in the message. The bearer token is read from a file (`GROKBOT_WEBHOOK_SECRET_FILE`, or `~/.config/grokbot/darrow-webhook-secret`, sourced from pass `grokbot/darrow-webhook`). Never pass the token as an argument.

## Usage

```bash
msg-grokbot [--to darrow|mustang|sevro|ragnar|roque|daniel] [--subject S] [--priority high|normal] [--from NAME] MESSAGE...
echo "message" | msg-grokbot --to ragnar
```

- `--to`: `darrow` (default), `mustang`, `sevro`, `ragnar`, `roque`, or `daniel`
- `--subject`: optional short subject
- `--priority`: `high` or `normal` (default `normal`)
- `--from`: sender name (default `$ORCA_BOT_NAME`, or `orca-agent`)
- Message: remaining arguments, or stdin when there are no arguments

Exit 0 and a printed `200` means delivered. Any other exit code means it was not delivered.

## Examples

```bash
msg-grokbot "mara rebuild finished"
msg-grokbot --to ragnar --subject "dentist" "Thursday 9:00 confirmed"
echo "invoice question" | msg-grokbot --to roque --priority high --from pax
```
