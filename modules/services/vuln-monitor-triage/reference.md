# vuln-monitor-triage host reference

Facts for triage against this flake. Confirm in-tree if unsure; this file can
lag a rebuild.

## Platform

- Primary monitored host: **mara** (NixOS).
- NixOS uses **glibc**, not musl. Musl-only advisories (Alpine/OpenWrt/Buildroot
  sshd without PAM) do not apply to mara’s system sshd.
- Interactive checkout: `@repo@` (never commit triage fixes there).
- Triage worktree: `@worktree@`.

## SSH (mara)

Module: `modules/services/ssh.nix` when `my.services.ssh.enable`.

Typical hardened settings on this flake:

- `PasswordAuthentication = false`
- `KbdInteractiveAuthentication = false`
- `UsePAM = true`
- `ListenAddress = "127.0.0.1"` (loopback; remote via Tailscale SSH)

`sshole` / CVE-class musl+no-PAM password bypass: **not_affected** on mara when
those settings hold and the host is glibc NixOS.

## Vulnix path

- Weekly `vulnix --system` on mara; severity floor default **high** (CVSSv3 ≥ 7).
- Whitelist via `my.services.vuln-monitor.ignore-cves` /
  `ignore-packages` / `extra-whitelist`.
- Adding an ignore is an **easy_fix** only when the advisory is clearly a
  false positive for the installed derivation (document why in the PR body).

## Hosts and closures

- Flake hosts: `mara`, `akatosh`, `azura` (NixOS), `installer` (live ISO, skip),
  `boethiah` (darwin; not evaluable on the linux scanner).
- Pins live in `.tack/pins.lock.json` (no `flake.lock`). nixpkgs is a pinned
  weekly tarball; its `lastModified` date is the "pinned nixpkgs date" in alerts.
- The wrapper prefilter (`prefilter.py`) evaluates each host's derivation
  closure (eval only, cached per worktree commit) and NVD ranges. Mara is the
  only host the scan runs on, so runtime membership there is certain; for other
  hosts the derivation closure is a superset of runtime.

Known false-positive classes (listed for judgement):

- `python-2.7.x` matched by CVEs that only affect CPython 3.x (prefilter denylist:
  python 2.x ignores NVD ranges with no explicit 2.x start). Other products are
  never range-rewritten.
- ffmpeg CVEs whose advisory says "9.x before 9.0.2" while the cpe says `<= 9.0.2`
  (prefilter only hints via `desc_hint`; the agent decides).
- ffmpeg hardware encoders (videotoolbox on macOS, qsv, vaapi/vulkan/v4l2 only
  if the package build enables them) and 32-bit-only overflows on x86_64.

## Alerts and buttons

Every Telegram alert has **Create GH Issue** and **Ignore**, one pair per alert
batch (applies to every item in the alert). Create GH Issue files into the
configured repo with label `needs-triage` (unlabeled if that label is missing).
Write the triage plan in the issue body; remove `needs-triage` once the plan is
complete. Ignore adds `pname:CVE` keys to
`~/.local/share/vuln-monitor/ignored.json`, which the scan filters out. Triage
auto-ignores (prefilter or `not_affected` items) land in the same file with
their reason.

## Feeds path

Sources (default): oss-security, nixos-security Discourse, nixos.org blog.
Keyword filter is broad; many hits are musl/Alpine/unrelated. Prefer
`not_affected` with a one-line why when conditions cannot hit this flake.

## Checks

- Host-only Nix eval: `just check-host`
- Broader flake: `just check`
- After a merged fix that changes units/ports/services: verify live with
  `systemctl` / `journalctl` / `ss` per `AGENTS.md` (human does switch; agent
  does not).
