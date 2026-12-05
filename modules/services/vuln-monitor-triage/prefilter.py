#!/usr/bin/env python3
"""Deterministic vuln-monitor prefilter (stdlib only).

For each vulnix inbox item decide, per flake host, whether the package is in
the host's derivation closure (evaluate only; nothing is built) and whether any
version present there falls inside an NVD affected range. Items that are in no
host closure, or whose pinned version is outside every NVD range, are marked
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


CVE_RE = re.compile(r"CVE-\d{4}-\d{4,}")
NVD_TTL = 7 * 86400


def nvd(cve, cache_dir):
    if not CVE_RE.fullmatch(cve or ""):
        return None
    path = os.path.join(cache_dir, "nvd", f"{cve}.json")
    if os.path.exists(path) and time.time() - os.path.getmtime(path) < NVD_TTL:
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
    """Advisory prose suggesting the pinned version is fixed. Hint for the agent only; never suppresses."""
    if re.search(r"through|up to|and earlier|and prior|<=|regression|reintroduc|introduced", desc, re.I):
        return None
    for bound in re.findall(r"(?:before|prior to|earlier than|fixed in)\s+(?:version\s+)?v?(\d+(?:\.\d+)+)", desc, re.I):
        if vtuple(bound)[:1] == vtuple(version)[:1] and vcmp(version, bound) >= 0:
            return f"description says fixed before {bound}; pinned {version} >= {bound}"
    return None


def python2_only_ranges(pname, version, rs):
    """Denylist: CPython 3.x CVEs are listed in NVD as "<3.10.21" etc, which text-matches python 2.7.

    Only for python 2.x, keep ranges that explicitly start at/below 2.x (or exact); drop
    ranges with no lower bound or a lower bound >= 3.
    """
    if pname != "python" or not version.startswith("2."):
        return rs
    keep = []
    for r in rs:
        if r["version"] not in ("*", "-"):
            keep.append(r)
            continue
        lo = r["si"] or r["se"]
        if lo and vtuple(lo)[:1] <= (2,):
            keep.append(r)
    return keep


def classify(item, closures, cache_dir):
    pname = item["pname"]
    version = item["name"][len(pname) + 1 :] if item["name"].startswith(pname + "-") else ""
    hosts = sorted(h for h, names in closures.items() if item["name"] in names)
    others = {h: [v for v in versions_in(names, pname) if v != version] for h, names in closures.items()}
    base = {"key": item["key"], "version": version, "other_versions": {h: v for h, v in others.items() if v}}
    data = nvd(item["cve"], cache_dir)
    desc = description(data)
    base["description"] = desc[:400]
    if not hosts:
        # Live scan vs flake evals can drift (unswitched bump, rename): fail open, never ignore.
        return {**base, "status": "candidate", "hosts": [], "range": "unknown",
                "reason": f"{item['name']} not found in flake host evals (live system may differ); agent must check"}
    rs = ranges_for(data, pname) if data else None
    if rs is None or not version:
        return {**base, "status": "candidate", "hosts": hosts, "range": "unknown",
                "reason": "no usable NVD version ranges for this product"}
    rs = python2_only_ranges(pname, version, rs)
    shown = "; ".join(fmt_range(r) for r in rs[:6]) or "no range applies to python 2.x"
    if not any(in_range(version, r) for r in rs):
        return {**base, "status": "suppress", "hosts": [], "range": "out",
                "reason": f"{version} outside every NVD affected range ({shown})"}
    out = {**base, "status": "candidate", "hosts": hosts, "range": "in", "reason": f"{version} in NVD range ({shown})"}
    hint = fixed_hint(desc, version)
    if hint:
        out["desc_hint"] = hint
    return out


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
