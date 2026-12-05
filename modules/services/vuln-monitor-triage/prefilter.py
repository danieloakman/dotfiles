#!/usr/bin/env python3
"""Deterministic vuln-monitor prefilter (stdlib only).

For each vulnix inbox item decide, per flake host, whether the package is in
the host's derivation closure (evaluate only; nothing is built) and whether any
version present there falls inside an NVD affected range. Items that are in no
host closure, or whose pinned version is outside every NVD range (or already fixed per the
advisory text), are marked
`suppress`; the rest are `candidate` and left to the triage agent.

Usage: prefilter.py INBOX WORKTREE CACHE_DIR OUT
"""
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone

NIX_FLAGS = ["--extra-experimental-features", "nix-command flakes"]
NVD_URL = "https://services.nvd.nist.gov/rest/json/cves/2.0?cveId="
NVD_DELAY = 6.5  # public API: 5 req / 30 s without a key
EXCLUDED_HOSTS = {"installer"}  # live ISO, not a production host
# Darwin hosts cannot be evaluated on linux (platform mismatch).
UNEVALUABLE = ["boethiah (darwin; needs aarch64-darwin evaluator)"]


def vtuple(v):
    return tuple(int(x) for x in re.findall(r"\d+", v))


def vcmp(a, b):
    ta, tb = vtuple(a), vtuple(b)
    n = max(len(ta), len(tb))
    ta += (0,) * (n - len(ta))
    tb += (0,) * (n - len(tb))
    return (ta > tb) - (ta < tb)


def norm(s):
    return re.sub(r"[-_.]", "", s.lower())


def ranges_for(nvd, pname):
    """Vulnerable cpeMatch entries whose product matches pname.

    Returns None when NVD data has no entry for that product (unknown).
    """
    out = []
    vuln = (nvd.get("vulnerabilities") or [{}])[0].get("cve", {})
    for cfg in vuln.get("configurations", []) or []:
        for node in cfg.get("nodes", []) or []:
            for m in node.get("cpeMatch", []) or []:
                if not m.get("vulnerable", True):
                    continue
                parts = m.get("criteria", "").split(":")
                if len(parts) < 6:
                    continue
                if norm(parts[4]) != norm(pname):
                    continue
                out.append(
                    {
                        "version": parts[5],
                        "si": m.get("versionStartIncluding"),
                        "se": m.get("versionStartExcluding"),
                        "ei": m.get("versionEndIncluding"),
                        "ee": m.get("versionEndExcluding"),
                    }
                )
    if out and any(r["si"] or r["se"] for r in out):
        # NVD lists maintenance branches (3.11.x, 3.12.x...) next to an unbounded
        # "<3.10.21" entry; treat the latter as starting at its branch (3.10.0)
        # so it does not cover unrelated older series (python 2.7).
        for r in out:
            end = r["ei"] or r["ee"]
            if end and not (r["si"] or r["se"]) and r["version"] in ("*", "-"):
                r["si"] = ".".join(re.findall(r"\d+", end)[:2] + ["0"])
    return out or None


def in_range(version, r):
    if r["version"] not in ("*", "-"):
        return vcmp(version, r["version"]) == 0
    if r["si"] and vcmp(version, r["si"]) < 0:
        return False
    if r["se"] and vcmp(version, r["se"]) <= 0:
        return False
    if r["ei"] and vcmp(version, r["ei"]) > 0:
        return False
    if r["ee"] and vcmp(version, r["ee"]) >= 0:
        return False
    return True


def fmt_range(r):
    lo = r["si"] and f">={r['si']}" or r["se"] and f">{r['se']}" or ""
    hi = r["ei"] and f"<={r['ei']}" or r["ee"] and f"<{r['ee']}" or ""
    if r["version"] not in ("*", "-"):
        return f"=={r['version']}"
    return ",".join(x for x in (lo, hi) if x) or "all"


def run(cmd, cwd=None):
    return subprocess.run(cmd, cwd=cwd, check=True, capture_output=True, text=True).stdout


def host_closures(worktree, cache_dir):
    head = run(["git", "-C", worktree, "rev-parse", "HEAD"]).strip()
    hosts = json.loads(
        run(["nix", *NIX_FLAGS, "eval", "--json", ".#nixosConfigurations", "--apply", "builtins.attrNames"], worktree)
    )
    hosts = [h for h in hosts if h not in EXCLUDED_HOSTS]
    closures = {}
    for h in hosts:
        cache = os.path.join(cache_dir, f"closure-{head}-{h}.json")
        if os.path.exists(cache):
            closures[h] = json.load(open(cache))
            continue
        drv = run(
            ["nix", *NIX_FLAGS, "eval", "--raw", f".#nixosConfigurations.{h}.config.system.build.toplevel.drvPath"],
            worktree,
        ).strip()
        names = set()
        for p in run(["nix-store", "-qR", drv]).split():
            if p.endswith(".drv"):
                names.add(re.sub(r"^/nix/store/[a-z0-9]{32}-", "", p)[: -len(".drv")])
        closures[h] = sorted(names)
        tmp = cache + ".tmp"
        json.dump(closures[h], open(tmp, "w"))
        os.replace(tmp, cache)
    return closures


def versions_in(names, pname):
    rx = re.compile(r"^" + re.escape(pname) + r"-(\d[0-9A-Za-z._+]*)$")
    return sorted({m.group(1) for n in names if (m := rx.match(n))}, key=vtuple)


_last_nvd = [0.0]


def nvd(cve, cache_dir):
    path = os.path.join(cache_dir, "nvd", f"{cve}.json")
    if os.path.exists(path):
        return json.load(open(path))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    headers = {"User-Agent": "vuln-monitor-prefilter/1.0"}
    if os.environ.get("NVD_API_KEY"):
        headers["apiKey"] = os.environ["NVD_API_KEY"]
    for attempt in range(4):
        wait = NVD_DELAY - (time.time() - _last_nvd[0])
        if wait > 0 and not os.environ.get("NVD_API_KEY"):
            time.sleep(wait)
        _last_nvd[0] = time.time()
        try:
            req = urllib.request.Request(NVD_URL + cve, headers=headers)
            with urllib.request.urlopen(req, timeout=30) as resp:
                data = json.load(resp)
            json.dump(data, open(path, "w"))
            return data
        except urllib.error.HTTPError as e:
            if e.code in (403, 429, 503):
                time.sleep(15 * (attempt + 1))
                continue
            return None
        except Exception:
            return None
    return None


def description(nvd_doc):
    cve = ((nvd_doc or {}).get("vulnerabilities") or [{}])[0].get("cve", {})
    for d in cve.get("descriptions", []):
        if d.get("lang") == "en":
            return d.get("value", "")
    return ""


def fixed_hint(desc, version):
    """NVD cpe data often lags the prose; detect 'before X' text the pinned version already meets."""
    if re.search(r"through|up to|and earlier|and prior|<=", desc, re.I):
        return None
    for bound in re.findall(r"(?:before|prior to|earlier than|fixed in)\s+(?:version\s+)?v?(\d+(?:\.\d+)+)", desc, re.I):
        if vtuple(bound)[:1] == vtuple(version)[:1] and vcmp(version, bound) >= 0:
            return f"description says fixed before {bound}; pinned {version} >= {bound}"
    return None


def classify(item, closures, cache_dir):
    pname = item["pname"]
    version = item["name"][len(pname) + 1 :] if item["name"].startswith(pname + "-") else ""
    # Exact derivation vulnix flagged; other versions of the pname are informational only.
    hosts = sorted(h for h, names in closures.items() if item["name"] in names)
    others = {h: [v for v in versions_in(names, pname) if v != version] for h, names in closures.items()}
    base = {"key": item["key"], "version": version, "other_versions": {h: v for h, v in others.items() if v}}
    if not hosts:
        return {**base, "status": "suppress", "hosts": [], "reason": f"{item['name']} is not in any host closure ({', '.join(closures)})"}
    data = nvd(item["cve"], cache_dir)
    desc = description(data)
    base["description"] = desc[:400]
    rs = ranges_for(data, pname) if data else None
    if rs is None or not version:
        return {**base, "status": "candidate", "hosts": hosts, "range": "unknown",
                "reason": "no usable NVD version ranges for this product"}
    shown = "; ".join(fmt_range(r) for r in rs[:6])
    if not any(in_range(version, r) for r in rs):
        return {**base, "status": "suppress", "hosts": [], "range": "out",
                "reason": f"{version} outside every NVD affected range ({shown})"}
    hint = fixed_hint(desc, version)
    if hint:
        return {**base, "status": "suppress", "hosts": [], "range": "in", "reason": f"already fixed: {hint}"}
    return {**base, "status": "candidate", "hosts": hosts, "range": "in", "reason": f"{version} in NVD range ({shown})"}


def nixpkgs_pin(worktree):
    lock = json.load(open(os.path.join(worktree, ".tack", "pins.lock.json")))["nixpkgs"]
    date = datetime.fromtimestamp(lock["lastModified"], timezone.utc).strftime("%Y-%m-%d")
    return {"rev": lock["rev"], "date": date}


def main():
    inbox, worktree, cache_dir, out = sys.argv[1:5]
    os.makedirs(cache_dir, exist_ok=True)
    items = json.load(open(inbox)).get("items", [])
    closures = host_closures(worktree, cache_dir)
    result = {
        "nixpkgs": nixpkgs_pin(worktree),
        "hosts_checked": sorted(closures),
        "hosts_unchecked": UNEVALUABLE,
        "closure_note": "derivation closure (build + runtime); superset of runtime closure",
        "items": [classify(i, closures, cache_dir) for i in items],
    }
    tmp = out + ".tmp"
    json.dump(result, open(tmp, "w"), indent=1)
    os.replace(tmp, out)


if __name__ == "__main__":
    main()
