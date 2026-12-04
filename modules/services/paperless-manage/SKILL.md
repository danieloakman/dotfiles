---
name: paperless-manage
description: >-
  Run Paperless-ngx admin tasks via the NixOS paperless-manage wrapper
  (export/import, reindex, retag, sanity check, mail fetch, superuser).
  Invoke with /paperless-manage for ops on this host — not ambient Paperless chat.
disable-model-invocation: true
---

# paperless-manage

## When to use

NixOS wraps Paperless Django management commands as `paperless-manage`. Use it
for ops/admin work — not day-to-day browsing (use the web UI / API for that).

Service config: `modules/services/paperless.linux.nix`.
UI: `https://@domain@`

## How to invoke

`paperless-manage` is the NixOS wrapper around Django `manage.py` (env, dirs and
redis preloaded). It runs only as `root` or the `@user@` service user; any other
user gets "must be run as 'root' or user '@user@'" (exit 2). Must run on the host
where Paperless is enabled (not a Docker `compose exec` install).

Bots (login user, no root, no password) go through sudo:

```bash
sudo -n -u @user@ -g @user@ paperless-manage <subcommand> [args...]
```

Always use `-n` so a missing rule fails fast instead of hanging on a password
prompt. Run `paperless-manage` by bare name (resolved to
`/run/current-system/sw/bin/paperless-manage`, which is what the sudo rule
matches). Do not call it without sudo as the login user.

### No-password commands (exact strings, nothing else)

The rule is `security.sudo.extraRules` in `modules/services/paperless.linux.nix`,
for the login user only, runas `@user@:@user@`. Argument strings match literally:
no extra flags, no extra arguments, no `--settings`/`--pythonpath`.

- `help`
- `help document_sanity_checker`, `help showmigrations`
- `document_sanity_checker`, `document_sanity_checker --no-progress-bar`
- `showmigrations`, `showmigrations --plan`

Anything else (even `help <other>`, `document_exporter`, `document_index`,
`document_retagger`, `mail_fetcher`, `migrate`, `shell`, `createsuperuser`,
`document_importer`, `document_renamer`) prompts for a password, so under `-n` it
fails with "a password is required". Those need root: do not work around it,
ask Daniel to run the command (or to widen the rule in the module via a PR).

## Safe defaults

- Read-only / diagnostic first (`document_sanity_checker`, `showmigrations`).
- For export/import/rename: confirm target paths with Daniel; never use
  `--delete` on an unknown directory.
- Do not print secrets, DB dumps, tokens or export passphrases into chat.
- Long jobs (reindex, archiver, full export): run in background and monitor.

## Reading documents (no manage command needed)

Reading content is done through the REST API on the loopback address, not
through `paperless-manage`. Base URL `http://127.0.0.1:@port@` (public UI:
`https://@domain@`). Auth is a token header; the token file is the sops secret
`/run/secrets/paperless_api_token` (readable by the login user). Load it without
echoing it:

```bash
PAPERLESS_URL="http://127.0.0.1:@port@"
TOKEN="$(tr -d '\n' < /run/secrets/paperless_api_token)"
AUTH=(-H "Authorization: Token ${TOKEN}" -H "Accept: application/json")
```

- Search: `curl -sf --get "${AUTH[@]}" --data-urlencode "query=invoice" "$PAPERLESS_URL/api/documents/"`
- One document (OCR text in `content`, plus `title`, tags, correspondent):
  `curl -sf "${AUTH[@]}" "$PAPERLESS_URL/api/documents/ID/"`
- Original/archive file: `curl -sf "${AUTH[@]}" -o out.pdf "$PAPERLESS_URL/api/documents/ID/download/"`
- Lists: `/api/tags/`, `/api/correspondents/`, `/api/document_types/` (`?page_size=100`)

Writes (PATCH `/api/documents/ID/`, `bulk_edit`) and tag/classification policy
are covered by the paperless-triage skill; do not mutate without being asked.
Files on disk under `/var/lib/paperless/media` are owned by `@user@`, so the
login user generally cannot read them directly; use the API or an export.

## Command reference (what each does)

Run via the sudo form; only those listed above are passwordless.

- `help [subcommand]`: list commands / show flags
- `document_sanity_checker`: report orphan files, missing/corrupt originals or
  archives, bad permissions, empty content, missing thumbnails (read-only)
- `showmigrations [--plan]`: DB migration state (read-only)
- `document_exporter TARGET`: export documents + `manifest.json` (backup).
  Flags: `-d/--delete`, `-z/--zip`, `--data-only`, `--no-progress-bar`,
  `--passphrase`, see reference.md
- `document_importer SOURCE`: restore an export into an empty install
  (`--data-only` for empty DB only)
- `document_index reindex|optimize`: rebuild / tune the search index
- `document_retagger`: re-run matching rules (`-c` correspondents, `-T` tags,
  `-t` types, `-s` storage paths; nothing happens with none of these)
- `document_create_classifier`: retrain the auto-matching model
- `document_thumbnails`, `document_archiver` (PDF/A, slow),
  `document_renamer` (moves files after filename-format change; back up first)
- `mail_fetcher`: fetch mail now
- `createsuperuser`, `migrate`, `shell`, `check`: Django admin built-ins (root)

Import expects an **empty** DB/install unless `--data-only`.

## Layout on this host

- Data: `/var/lib/paperless`; consume: `/var/lib/paperless/consume`
- Media: `/var/lib/paperless/media` (the host's `media-dir` option is only
  asserted non-null here; it is not wired to `services.paperless.mediaDir`)
- Redis: `unix:///run/redis-paperless/redis.sock`
- Scheduled exporter (`services.paperless.exporter`) is not enabled; exports
  only happen when someone runs `document_exporter`.
- Secret key lives in `/var/lib/paperless/nixos-paperless-secret-key.env`
  (service-user only; never read or print it)
- Service user: `@user@`; URL: `https://@domain@`

Drop files into the consume directory to ingest.

## Caveats

- `Permission denied` on the secret key env file means the wrapper was run as
  the login user; use the sudo form.
- sudo `-n` + not-allowed command = "a password is required"; treat as "needs
  Daniel", not a bug to bypass.
- The rule only exists after the host is rebuilt with this module; if allowed
  commands still fail, tell Daniel the config is not switched yet.

## Additional resources

- Command details and flags: [reference.md](reference.md)
- Upstream: https://docs.paperless-ngx.com/administration/#management-commands
