---
name: zoho-email
description: >-
  Zoho Mail REST CLI (list, search, read, attachments, draft, send) for the AU
  region. UNVERIFIED on the free plan until zoho-email probe reports ok. Prefer
  draft over send; send needs an explicit --send flag.
---

# zoho-email

**UNVERIFIED on Zoho free plan** until `zoho-email probe` returns `"verdict":"ok"`. The current refresh token is CRM-scoped only; Mail needs a new Self Client grant with:

`ZohoMail.accounts.READ,ZohoMail.folders.READ,ZohoMail.messages.READ,ZohoMail.messages.CREATE`

No IMAP/POP/SMTP on free — REST only. Creds: `pass` `api_keys/lensofbrown/zoho/{client_id,client_secret,refresh_token}`.

## Hard rules for agents

- Run **`zoho-email probe`** first. If blocked (403 / plan / scope), stop and report; do not invent IMAP.
- JSON by default; `--table` / `-t` for a short table.
- **Draft by default.** `send` refuses without `--send`. Never send unless the user explicitly asked.
- Attachments: list metadata, then `attachments download` to disk — never paste binary into chat.
- Never print tokens or `pass` secrets.

## Probe

```bash
zoho-email probe
```

Read-only: accounts list + folders list. Distinguishes OK vs plan/permission/scope failure.

## Read

```bash
zoho-email folders
zoho-email list --folder <id> -m 20
zoho-email search invoice
zoho-email search 'sender:boss@example.com'
zoho-email read <messageId> --folder <id>
zoho-email attachments <messageId> --folder <id>
zoho-email attachments download <messageId> <attachmentId> --folder <id> -o ./file.pdf
```

Free-text search becomes `content:<query>`; strings containing `:` are passed through as Zoho `searchKey` syntax.

## Write

```bash
zoho-email draft --to a@b.com -s "Subject" --body "Hello"
zoho-email send --to a@b.com -s "Subject" --body "Hello" --send
```

`--body-file`, `--cc`, `--bcc`, `--from`, `--html` supported. Without `--from`, uses the account primary address when resolvable.
