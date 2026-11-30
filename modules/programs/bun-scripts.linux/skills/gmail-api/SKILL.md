---
name: gmail-api
description: >-
  Search, read, download attachments, and write Gmail (send, reply, forward,
  drafts, labels, archive/trash/star, edit) via the gmail-api CLI
  (token-efficient). Prefer this over the gws skill for all Gmail work except
  filters, watch, and non-Gmail Workspace.
---

# gmail-api

`gmail-api` is on PATH (Nix `bun-scripts`). Prefer it over `gws gmail +triage` / `+read` for search, read, and attachment download.

## Hard rules for agents

- Prefer **`search -j`** then **`read -j`** — never dump HTML unless the user asks.
- Do **not** use `-H` / `--html` unless explicitly needed (blows context).
- Search is metadata-only (`+triage` under the hood). Full body only via `read`.
- Attachments: **`attachments <id> -j`** then **`download <id> <filename>`** — never paste binary into chat.
- Filters / watch / non-Gmail → load the **gws** skill.
- **Writing**: see "Write commands" below. Never send, delete, or trash unless the user asked. Default to `--draft` or `--dry-run` first; real sends need `--yes`.

## Search

```bash
gmail-api search [keywords...] [flags]
gmail-api search -j -m 10 invoice
gmail-api search -f boss@example.com -s "receipt" -a 2025/01/01 -j
```

| Flag | Short | Meaning |
|------|-------|---------|
| `--from` | `-f` | `from:` |
| `--to` | `-t` | `to:` |
| `--subject` | `-s` | `subject:` |
| `--after` | `-a` | `after:YYYY/MM/DD` |
| `--before` | `-b` | `before:YYYY/MM/DD` |
| `--query` | `-q` | raw Gmail query fragment (AND) |
| `--max` | `-m` | max results (default 20) |
| `--json` | `-j` | compact JSON summaries |
| `--list` | `-l` | human listing (no picker) |

JSON hits: `{ query, messages: [{ id, from, subject, date }] }`.

Without `-j`/`-l`, interactive fzf/rofi pick then full-reads the chosen message (human use).

## Read

```bash
gmail-api read <id> -j
gmail-api read <id> -jF    # full bodyText (no 4k truncate)
gmail-api read <id> -jH    # include bodyHtml — avoid unless needed
```

`read -j` returns compact JSON: `id`, `subject`, `from`, `to`, `date`, `bodyText`.
Bodies over 4k chars are truncated unless `-F`; then `truncated` + `bodyLength` appear.
`read` does **not** include attachment metadata — use `attachments`.

## Attachments

```bash
gmail-api attachments <id> -j
gmail-api download <id> invoice.pdf
gmail-api download <id> -a -o ./inbox/
gmail-api download <id> -j          # sole attachment → ./<filename>
```

`attachments -j` → `{ id, attachments: [{ id, filename, mimeType, size, inline }] }`.
`download` writes decoded bytes to disk (default `./<filename>`). Selector is filename or attachment `id`; omit when there is exactly one. `--all` / `-a` downloads every part; `-o` is a file path (single) or `directory/` (trailing slash, or with `--all`).

## Typical agent flow

```bash
gmail-api search invoice -f exetel -j -m 5
gmail-api read 1a13e1eda3357799 -j
gmail-api attachments 1a13e1eda3357799 -j
gmail-api download 1a13e1eda3357799 statement.pdf -o ./statement.pdf
```

## Write commands

All write commands accept `-h`, `-j` (compact JSON), `--dry-run` / `-n` (no API write; prints what would happen). Sending (`send`, `reply`, `reply-all`, `forward`, `draft send`), `draft delete`, `labels delete` and permanent `delete` need `--yes` (`-y`); the guard is skipped only with `--dry-run`. Bulk `--query` mode also needs `--yes`. Only pass `--yes` after the user explicitly approved that exact action.

### Compose: send / reply / reply-all / forward

```bash
gmail-api send -t a@b.com --cc c@d.com --bcc e@f.com -s "Subject" --body "text" --dry-run
gmail-api send -t a@b.com -s "Report" --body-file report.html --html -a ./a.pdf -a ./b.png --yes
echo "body" | gmail-api send -t a@b.com -s "Hi" --body - --yes   # stdin: --body - or --body-file -
gmail-api reply <id> --body "Thanks" --yes          # same thread, In-Reply-To/References set, quotes original (--no-quote)
gmail-api reply-all <id> --body "..." --draft       # save as draft instead of sending (no --yes)
gmail-api forward <id> -t a@b.com --body "FYI" --yes          # re-attaches original files (--no-original-attachments)
gmail-api forward <id> -t a@b.com --body "FYI" --thread --yes # keep in original thread
```

- `--to`, `--cc`, `--bcc`, `--attach` repeat or comma-separate. `--html` makes `--body` HTML (plain alternative auto-added). `--from` picks a send-as alias.
- Reply recipients: Reply-To else From; reply-all adds To/Cc minus you. `--to`/`--cc` override. Subject gets `Re:`/`Fwd:` unless `-s`.
- Forward starts a new thread (Gmail behaviour) unless `--thread`.
- Attachments are base64 inline in the message: keep the raw total under ~17 MB (base64 adds ~33%; Gmail cap ~25 MB).
- Output: `{ sent: true, id, threadId }` or, with `--draft`, `{ draft, messageId, threadId }`.

### Drafts

```bash
gmail-api draft create -t a@b.com -s "Subj" --body "text" [-a file]     # also --reply <id> | --reply-all <id> | --forward <id>
gmail-api draft list -j [-m 20] [-q "to:a@b.com"]
gmail-api draft get <draft-id> -j [-F] [--html-body]
gmail-api draft update <draft-id> -s "New subject" --to x@y.com --body "new" [--html] [-a more.pdf] [--clear-attachments]
gmail-api draft delete <draft-id> --yes
gmail-api draft send <draft-id> --yes
```

Draft ids (`r123...`) differ from message ids. `update` changes only the fields passed (`--cc ""` clears cc); `--body` replaces the whole body; attachments are kept unless `--clear-attachments`. The draft's message id changes on every update; the draft id stays.

### Edit an existing message (immutable!)

Gmail messages cannot be edited. `gmail-api edit <id> [compose flags]`:
- id is a **draft's message id** → updates the draft in place.
- id is a **sent/received message** → errors unless `--replace`. `--replace` inserts a **new modified copy** (same thread and labels, original `Date`, original attachments incl. inline images) with the new subject/body/to/cc, and `--trash-original` moves the original to Trash. Nothing is delivered; recipients still have the original; the copy has a new id; inline images are copied with their Content-ID so `cid:` references keep working.

### Modify, trash, delete, batch

```bash
gmail-api modify <id...> --read --star --archive --add-label Work --remove-label Todo -j
gmail-api modify <id> --unread --unstar --unarchive    # --spam / --not-spam also exist
gmail-api trash <id...> | untrash <id...>
gmail-api delete <id...> --yes                          # PERMANENT, needs the mail.google.com scope
gmail-api modify -q "from:news@x.com older_than:1y" --archive -m 200 --dry-run   # bulk by search; real run needs --yes
gmail-api batch trash -q "label:zz-temp" --yes          # batch <modify|trash|untrash|delete> = same commands
gmail-api thread modify <thread-id> --archive | thread trash <thread-id> | thread untrash <thread-id>
```

Labels accept a name (case-insensitive) or id; system labels (`INBOX`, `STARRED`, `UNREAD`, ...) work by name. Multiple ids use one `batchModify` call. `trash`/`untrash`/`delete` reject label flags. `trash`/`untrash`/`delete` over many ids run one by one: a failure reports how many were done before it. `--query` resolves up to `--max` (default 100) ids first; always `--dry-run` first.

### Labels

```bash
gmail-api labels -j [--all]                 # user labels (+ system with --all)
gmail-api labels create "Project/X" [--bg "#16a766" --text "#ffffff"]
gmail-api labels rename "Project/X" "Project/Y"
gmail-api labels color "Project/Y" --bg "#fb4c2f" --text "#ffffff"
gmail-api labels delete "Project/Y" --yes   # removes label from messages; mail is kept
```

Colors must be in Gmail's fixed palette or the API rejects them.

### OAuth scopes / re-authorize

Auth is the `gws` login. Writing needs `gmail.modify` (labels, trash, drafts, insert), `gmail.compose`/`gmail.send` (drafts, sending); **permanent delete needs the full `https://mail.google.com/` scope**. On `insufficient authentication scopes` the CLI prints the fix. Re-authorize (interactive, on a desktop): `gws auth login --scopes <comma-separated scopes>` (this replaces the scope set, so include other services' scopes you use), then `gws-auth-store` to sync credentials to headless hosts. Tell the user; do not attempt interactive login yourself.
