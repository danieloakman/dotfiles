---
name: ask-via-telegram
description: >-
  Ask the user for help over Telegram DM, blocking or async. Use when an agent
  or bot is blocked on something only a human can do or decide (login, captcha,
  2FA, approval, missing info, a choice between options). Invoke explicitly
  with /ask-via-telegram; never ambient.
disable-model-invocation: true
---

# Ask via Telegram

Sends the user a Telegram DM and gets their answer back. Always uses the
`agent` instance of telegram-bots. Two modes:

- Blocking (default): waits for the answer and prints it.
- Async (`--async`): prints an ask id and returns. Fetch the answer later with
  `answer <id>`, or have a bot woken when it arrives.

```bash
# Blocking: stdout is the key pressed
telegram-bots --instance agent ask \
  --choice <key>=<Label> [--choice <key>=<Label> ...] \
  --timeout <secs> "<text>"

# Async: stdout is the ask id
id=$(telegram-bots --instance agent ask --async \
  --choice <key>=<Label> [...] --timeout <secs> [--wake-bot <bot>] "<text>")

# Later: check once, or wait up to N seconds
telegram-bots --instance agent answer "$id" [--wait <secs>]
```

- `--choice key=Label`: repeatable. With choices only a button press answers.
- Without `--choice` (free text), the user answers ONLY with a direct Telegram Reply to the ask message; the DM says so. Other messages are ignored.
- `--timeout <secs>`: default 600. Set it to how long the answer stays useful; async asks can use hours (e.g. 86400).
- `--wake-bot <bot>` (async only): when the ask is answered, cancelled or expires, the daemon also sends that Orca bot a plain handoff `[telegram agent ask=<id> status=<status>]` followed by the key or text. Without it you must poll.
- `--wake-chat <chat-id>` (needs `--wake-bot`): land the wake handoff in that chat of the bot instead of its Home chat (the default). Use it so the answer returns to the chat you are working in. Orca sets no env var with your chat id: run `orca bot chats` from your own chat and take the `id` of the row marked `"self": true`. Passes `--chat <id>` to `orca orchestration send`.
- Orca bots: default to `--async --wake-bot <your bot name> --wake-chat <your chat id>`, so the answer is delivered to the chat you are working in and you can end your turn. Get the id with `orca bot chats` (the `"self": true` row). Keep the ask id in case the wake is missed.
- Goes to `chatIds[0]` of the instance; override with `--chat-id` or `TELEGRAM_BOTS_CHAT_ID`.

## `answer` output and exit codes
- `answered <key|text>`: exit 0
- `pending`: exit 2 (not answered yet; with `--wait`, still not after the wait)
- `expired` or `cancelled`: exit 3 (`cancelled` = the user pressed the `cancel` key)
- Any other failure (e.g. unknown id): exit 1

Asks survive daemon restarts. Results stay available for 24h after the ask is answered or expires. The first answer wins; later presses do nothing.

## When to use
Only when you are blocked and cannot proceed without the user:
- A manual step: login, captcha, 2FA, physical action.
- An approval for something risky or irreversible.
- Missing information only they have.
- A decision between a few options you cannot pick yourself.

Do not use it for status updates, progress reports, or questions you can
answer from the code, docs or context.

Prefer async when you have other work to do meanwhile or the user may take long.
Prefer blocking when you cannot continue anyway.

## Examples
- Manual step: `--choice done=Done --choice cancel=Skip`
- Approval: `--choice yes=Approve --choice no=Deny`
- Pick one: `--choice a="Option A" --choice b="Option B" --choice cancel=Skip`

## Rules
- Use only `--instance agent`. Do not use an `orca` instance: there `ask --choice` prints a bare message id immediately, does not wait, the press arrives as a message to that instance's own bot, and `--async` and `answer` do not work.
- Always pass `--choice` when the options are known. `post --button` presses are dropped on instances without `callbackCommand`.
- Blocking: treat stdout that is not exactly one of your `--choice` keys as no answer.
- Blocking timeout (non-zero exit, error `ask timed out`), `expired`, `cancelled`, or a skip/cancel key means no answer: stop, do not retry or work around it, report to whoever asked you.
- Async: do not treat `pending` as an answer. Keep the ask id; if you lose it you cannot fetch the result.
- Text must be self-contained: who is asking (bot/agent/project), what is blocked, what you need from the user, and any URL or context they need to act. For a browser login, include the noVNC URL, the site and the step.
- One question per call.
- Never put secrets in the text: it is sent to Telegram and stored on disk until 24h after the ask settles.
