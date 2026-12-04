---
name: ask-via-telegram
description: >-
  Ask Daniel a question or hand him a manual task (login, captcha, 2FA,
  approval) over Telegram DM and block until he answers. Invoke explicitly
  with /ask-via-telegram; never ambient.
disable-model-invocation: true
---

# Ask via Telegram

Blocks until Daniel presses a button, then prints the chosen key.

```bash
telegram-bots --instance agent ask --choice done=Solved --choice cancel=Skip --timeout 1800 "<text>"
```

- `--choice key=Label`: repeatable; stdout is the key pressed.
- `--timeout <secs>`: default 600.
- Goes to `chatIds[0]` of the instance; override with `--chat-id` or `TELEGRAM_BOTS_CHAT_ID`.

## Rules
- Use only `--instance agent`. On an `orca` instance, `ask` prints a bare message id immediately and does not wait.
- Always pass `--choice`. `post --button` presses are dropped on instances without `callbackCommand`.
- Treat stdout that is not exactly one of your `--choice` keys as no answer.
- Timeout (non-zero exit, error `ask timed out`) or `cancel` means no answer: stop, do not retry or work around it, report to the user.
- Text must name the site/bot, the step needed, and any URL to open. Include the noVNC URL only when the task is a browser login.
- One question per call. Do not put secrets in the text.
