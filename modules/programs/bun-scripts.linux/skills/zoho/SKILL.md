---
name: zoho
description: >-
  Zoho CRM and Zoho Mail via zoho-crm / zoho-email CLIs (AU region). List,
  search, get, create, update CRM leads/contacts/accounts/deals; list, search,
  read, attachments, draft, send Mail. Prefer over browser automation. No
  delete. Mail: draft by default; send needs --send.
---

# zoho

`zoho-crm` and `zoho-email` are on PATH (Nix `bun-scripts`). AU Self Client; creds from `pass` under `api_keys/lensofbrown/zoho/{client_id,client_secret,refresh_token}`.

## Shared rules

- Auth via `pass` paths above. Never print access tokens or `pass` secrets.
- Output is **JSON by default**. Use `--table` / `-t` only when a short human table helps.
- **No delete** anywhere. Create/update/send only when the user asked.
- Mail: **draft by default.** `send` refuses without `--send`.
- Mail: run **`zoho-email probe`** first. If blocked (403 / plan / scope), stop and report; do not invent IMAP.

## CRM (`zoho-crm`)

Modules: `leads`, `contacts`, `accounts`, `deals` only (free edition; no custom modules/fields). Keep calls cheap: narrow `--fields`; raise `--max` sparingly (5000 credits/day). `search` uses **COQL** (`ZohoCRM.coql.READ`), not `/search` (that needs `ZohoSearch.securesearch.READ`).

```bash
zoho-crm list leads -m 10
zoho-crm list contacts --fields id,Last_Name,Email
zoho-crm search leads acme
zoho-crm get deals <id>
zoho-crm create leads --data '{"Last_Name":"Doe","Company":"Acme"}'
zoho-crm update contacts <id> --data '{"Phone":"+61…"}'
```

| Flag | Meaning |
|------|---------|
| `--fields` | CSV of field API names |
| `--max` / `-m` | page size / COQL limit (default 20) |
| `--page` | list page number |
| `--page-token` | list next-page token |
| `--data` | JSON object for create/update |
| `--table` / `-t` | concise table |

```bash
zoho-crm list leads -m 10
zoho-crm search contacts alice
zoho-crm get accounts <id>
```

## Mail (`zoho-email`)

Verified on free plan: `zoho-email probe` returns `"verdict":"ok"`; list/read/draft work; `send` unexercised. Scopes: `ZohoMail.accounts.READ,ZohoMail.folders.READ,ZohoMail.messages.READ,ZohoMail.messages.CREATE`. REST only (no IMAP/POP/SMTP). Attachments: list metadata, then download to disk — never paste binary into chat.

```bash
zoho-email probe
```

Read-only: accounts list + folders list. Distinguishes OK vs plan/permission/scope failure.

```bash
zoho-email folders
zoho-email list --folder <id> -m 20
zoho-email search invoice
zoho-email search 'sender:boss@example.com'
zoho-email read <messageId> --folder <id>
zoho-email attachments <messageId> --folder <id>
zoho-email attachments download <messageId> <attachmentId> --folder <id> -o ./file.pdf
```

Free-text search becomes `content:<query>`; strings containing `:` pass through as Zoho `searchKey` syntax.

```bash
zoho-email draft --to a@b.com -s "Subject" --body "Hello"
zoho-email send --to a@b.com -s "Subject" --body "Hello" --send
```

`--body-file`, `--cc`, `--bcc`, `--from`, `--html` supported. Without `--from`, uses the account primary address when resolvable.
