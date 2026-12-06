---
name: ask-via-telegram
description: >-
  Ask the user for help over Telegram DM. Use when blocked on something only a
  human can do or decide (login, captcha, 2FA, approval, missing info, a choice
  between options).
---

# Ask via Telegram

Read `~/.claude/skills/ask-via-telegram/SKILL.md` and follow it exactly.

Orca-bot defaults from that skill: use `--async --wake-bot <your bot name> --wake-chat <this chat id>`, then end your turn. Get the chat id from `orca bot chats` (the row with `"self": true`). Keep the ask id in case the wake is missed.
