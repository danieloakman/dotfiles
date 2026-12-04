---
name: ask-via-telegram
description: >-
  Ask the user for help over Telegram DM and block until they answer. Use
  when an agent or bot is blocked on something only a human can do or decide
  (login, captcha, 2FA, approval, missing info, a choice between options).
  Invoke explicitly with /ask-via-telegram; never ambient.
disable-model-invocation: true
---

# Ask via Telegram

Sends the user a Telegram DM with buttons, blocks until they press one, then
prints the chosen key. Always uses the `agent` instance of telegram-bots.

```bash
telegram-bots --instance agent ask \
  --choice <key>=<Label> [--choice <key>=<Label> ...] \
  --timeout <secs> "<text>"
```

- `--choice key=Label`: repeatable; stdout is the key pressed.
- `--timeout <secs>`: default 600. Set it to how long you can reasonably wait.
- Goes to `chatIds[0]` of the instance; override with `--chat-id` or `TELEGRAM_BOTS_CHAT_ID`.

## When to use
Only when you are blocked and cannot proceed without the user:
- A manual step: login, captcha, 2FA, physical action.
- An approval for something risky or irreversible.
- Missing information only they have.
- A decision between a few options you cannot pick yourself.

Do not use it for status updates, progress reports, or questions you can
answer from the code, docs or context.

## Examples
- Manual step: `--choice done=Done --choice cancel=Skip`
- Approval: `--choice yes=Approve --choice no=Deny`
- Pick one: `--choice a="Option A" --choice b="Option B" --choice cancel=Skip`

## Rules
- Use only `--instance agent`. On an `orca` instance, `ask` prints a bare message id immediately and does not wait.
- Always pass `--choice`. `post --button` presses are dropped on instances without `callbackCommand`.
- Treat stdout that is not exactly one of your `--choice` keys as no answer.
- Timeout (non-zero exit, error `ask timed out`) or a skip/cancel key means no answer: stop, do not retry or work around it, report to whoever asked you.
- Text must be self-contained: who is asking (bot/agent/project), what is blocked, what you need from the user, and any URL or context they need to act. For a browser login, include the noVNC URL, the site and the step.
- One question per call. Do not put secrets in the text.
