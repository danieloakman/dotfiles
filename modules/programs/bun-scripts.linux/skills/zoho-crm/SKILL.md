---
name: zoho-crm
description: >-
  List, search, get, create, and update Zoho CRM leads, contacts, accounts, and
  deals via the zoho-crm CLI (CRM REST API v8, AU region). Token-efficient JSON
  by default. No delete. Prefer this over browser automation for CRM work.
---

# zoho-crm

`zoho-crm` is on PATH (Nix `bun-scripts`). AU Self Client; creds from `pass` under `api_keys/lensofbrown/zoho/{client_id,client_secret,refresh_token}`.

## Hard rules for agents

- Output is **JSON by default**. Use `--table` / `-t` only when a short human table helps.
- Modules: `leads`, `contacts`, `accounts`, `deals` only (free edition; no custom modules/fields).
- **No delete command.** Create/update only when the user asked.
- Keep calls cheap: default `--fields` sets are narrow; raise `--max` sparingly (5000 credits/day).
- `search` uses **COQL** (`ZohoCRM.coql.READ`), not `/search` (that needs `ZohoSearch.securesearch.READ`).
- Never print access tokens or `pass` secrets.

## Commands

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

## Typical agent flow

```bash
zoho-crm list leads -m 10
zoho-crm search contacts alice
zoho-crm get accounts <id>
```
