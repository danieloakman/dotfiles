# Garage dev S3 (Mara)

Single-node Garage (`garage_2`) for grid-preview dev stress tests.
`my.services.garage.enable` (off by default, on for Mara).

- S3 API: `127.0.0.1:3900`, path-style only, region `garage`.
- Admin API: `127.0.0.1:3903`. RPC: `127.0.0.1:3901`. All local.
- Data: `/var/lib/garage/{meta,data}` on `/` (disk-guard alerts at 85%). Bucket quota 20GiB by default.
- Secrets: sops `garage_rpc_secret`, `garage_admin_token` rendered into `garage.env` (group `secrets`).

## CLI without sudo

The daemon runs as a DynamicUser, so `/var/lib/garage` is unreadable to the login user and the
stock `garage` wrapper fails with "Unable to read node key". `garage-cli-key.service` (root) copies
`node_key{,.pub}` to `/run/garage-cli/meta` (group `secrets`, 0440) and `GARAGE_CONFIG_FILE` points
at a client config using that dir. Same privilege as the RPC secret already readable by `secrets`.
The `garage` wrapper defaults `GARAGE_CONFIG_FILE` itself. Group `secrets` membership only applies to
new login sessions: an existing shell started before it was granted gets EACCES on `garage.env`
until re-login. `garage-dev-bootstrap` sets the config itself.

## Bootstrap (after the first switch)

```sh
garage-dev-bootstrap
```

Idempotent. Assigns the layout, creates bucket `grid-preview-images-dev` with a size quota,
creates key `grid-preview-dev`, grants read/write/owner, sets CORS (GET/PUT/HEAD from
`http://localhost:8081`, exposes `ETag`), and writes the key to pass entry
`api_keys/grid-preview/garage-dev` via stdin (rewritten when missing or stale). It prints no secrets.

Pass entry lines: `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY`, `S3_ENDPOINT`, `S3_REGION`, `S3_BUCKET`, `S3_PATH_STYLE`.

## Public access (Tailscale Funnel)

`my.services.garage.funnel.enable = true;` (default false) runs the `garage-funnel` oneshot:
node-level `tailscale funnel` on `:8443` proxying to `http://127.0.0.1:3900`.
Public URL: `https://mara.dinosaur-crocodile.ts.net:8443`.

- `svc:` Tailscale services cannot be Funnelled, so node-level is used. Mara's `:443` tailnet-only
  handlers (`/orca-status.json`, copyparty, ...) are untouched.
- Needs the `funnel` nodeAttr for Mara in the tailnet policy (admin console). Without it the unit
  fails with a clear message (no restart loop). Fix the policy, then `systemctl restart garage-funnel`.
- Protection is SigV4 only; there is no anonymous bucket policy. Turn the option off and switch to close it.
- SigV4 binds the Host header, so Convex and the phone must both use the same public URL (with `:8443`).

## Verify

```sh
systemctl is-active garage garage-funnel
ss -tlnp | grep 127.0.0.1:3900
export AWS_DEFAULT_REGION=garage   # plus AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY from pass (do not echo)
aws --endpoint-url http://127.0.0.1:3900 s3api head-object --bucket grid-preview-images-dev --key nope   # 404
aws --endpoint-url https://mara.dinosaur-crocodile.ts.net:8443 s3api head-object --bucket grid-preview-images-dev --key nope
```
