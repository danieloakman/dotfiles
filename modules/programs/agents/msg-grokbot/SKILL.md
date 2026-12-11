---
name: msg-grokbot
description: >-
  On Mara, message Daniel's Grok Bot assistants with the msg-grokbot CLI.
  Mustang (dev, default), Ragnar (personal life), Roque (Lens of Brown), or
  Daniel via Mustang. One-way; HTTP 200 means delivered.
---

# msg-grokbot

Use when an Orca bot or agent on Mara needs to message Daniel's Grok Bot assistants:

- **Mustang** — dev bot, and the default
- **Ragnar** — personal life
- **Roque** — Lens of Brown business
- **Daniel** — Daniel himself, via Mustang (`--to daniel`)

`msg-grokbot` is on PATH on Mara (Home Manager). Every message is POSTed to Mustang's webhook; Mustang relays it to `--to`. This is one-way: replies do not come back through this CLI.

Do not put secrets, tokens, or credentials in the message. The bearer token is read from a file (`GROKBOT_WEBHOOK_SECRET_FILE`, or `~/.config/grokbot/mustang-webhook-secret`). Never pass the token as an argument.

## Usage

```bash
msg-grokbot [--to mustang|ragnar|roque|daniel] [--subject S] [--priority high|normal] [--from NAME] MESSAGE...
echo "message" | msg-grokbot --to ragnar
```

- `--to`: `mustang` (default), `ragnar`, `roque`, or `daniel`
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
