"""Run: python3 -m unittest modules/services/vuln-monitor-triage/test_prefilter.py"""
import os
import sys
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(__file__))
import prefilter as p  # noqa: E402


def nvd_doc(*matches):
    return {"vulnerabilities": [{"cve": {"configurations": [{"nodes": [{"cpeMatch": list(matches)}]}]}}]}


def m(product, version="*", **kw):
    return {"vulnerable": True, "criteria": f"cpe:2.3:a:x:{product}:{version}:*:*:*:*:*:*:*", **kw}


CLOSURES = {"mara": ["python-2.7.18.12", "python-3.14.4", "ffmpeg-9.0.2"], "akatosh": ["ffmpeg-8.1.3", "ffmpeg-9.0.2"]}


class T(unittest.TestCase):
    def classify(self, pname, version, doc):
        item = {"key": f"{pname}:CVE-1", "pname": pname, "name": f"{pname}-{version}", "cve": "CVE-1"}
        with mock.patch.object(p, "nvd", return_value=doc):
            return p.classify(item, CLOSURES, "/nonexistent")

    def test_vcmp(self):
        self.assertEqual(p.vcmp("9.0.2", "9.0.2.0"), 0)
        self.assertLess(p.vcmp("2.7.18.12", "3.10.0"), 0)
        self.assertGreater(p.vcmp("3.14.6", "3.14.5"), 0)

    def test_python27_out_of_range(self):
        doc = nvd_doc(m("python", versionEndExcluding="3.10.21"), m("python", versionStartIncluding="3.11.0", versionEndExcluding="3.11.16"))
        r = self.classify("python", "2.7.18.12", doc)
        self.assertEqual((r["status"], r["range"]), ("suppress", "out"))

    def test_other_version_in_closure_is_not_the_finding(self):
        doc = nvd_doc(m("python", versionStartIncluding="3.14.0", versionEndExcluding="3.14.5"))
        self.assertEqual(self.classify("python", "2.7.18.12", doc)["status"], "suppress")

    def test_python39_stays_candidate(self):
        closures = {"mara": ["python-3.9.18"]}
        item = {"key": "python:CVE-1", "pname": "python", "name": "python-3.9.18", "cve": "CVE-1"}
        doc = nvd_doc(m("python", versionEndExcluding="3.10.21"), m("python", versionStartIncluding="3.11.0", versionEndExcluding="3.11.16"))
        with mock.patch.object(p, "nvd", return_value=doc):
            r = p.classify(item, closures, "/x")
        self.assertEqual(r["status"], "candidate")

    def test_python27_explicit_2x_range_stays_candidate(self):
        doc = nvd_doc(m("python", versionStartIncluding="2.7.0", versionEndExcluding="2.7.19"))
        self.assertEqual(self.classify("python", "2.7.18.12", doc)["status"], "candidate")

    def test_name_drift_fails_open(self):
        item = {"key": "ffmpeg:CVE-1", "pname": "ffmpeg", "name": "ffmpeg-9.0.2", "cve": "CVE-1"}
        with mock.patch.object(p, "nvd", return_value=nvd_doc(m("ffmpeg"))):
            r = p.classify(item, {"mara": ["ffmpeg-9.0.3"]}, "/x")
        self.assertEqual(r["status"], "candidate")
        self.assertIn("not found in flake host evals", r["reason"])

    def test_ffmpeg_end_excluding_pinned_is_out(self):
        r = self.classify("ffmpeg", "9.0.2", nvd_doc(m("ffmpeg", versionEndExcluding="9.0.2")))
        self.assertEqual(r["status"], "suppress")

    def test_ffmpeg_through_includes_pinned(self):
        r = self.classify("ffmpeg", "9.0.2", nvd_doc(m("ffmpeg", versionEndIncluding="9.0.2")))
        self.assertEqual((r["status"], r["hosts"]), ("candidate", ["akatosh", "mara"]))

    def test_prose_fix_is_hint_only_never_suppresses(self):
        doc = nvd_doc(m("ffmpeg", versionEndIncluding="9.0.2"))
        doc["vulnerabilities"][0]["cve"]["descriptions"] = [{"lang": "en", "value": "FFmpeg before 8.1.3 and 9.x before 9.0.2 has a bug"}]
        r = self.classify("ffmpeg", "9.0.2", doc)
        self.assertEqual(r["status"], "candidate")
        self.assertIn("fixed before 9.0.2", r["desc_hint"])

    def test_regression_prose_gives_no_hint(self):
        self.assertIsNone(p.fixed_hint("Fixed in 9.0.1. A regression in 9.0.2 reintroduces the bug.", "9.0.2"))
        self.assertIsNone(p.fixed_hint("Introduced before 9.0.1 and fixed in 9.0.1", "9.0.2"))

    def test_bad_cve_id_not_fetched(self):
        self.assertIsNone(p.nvd("../../tmp/x", "/nonexistent"))

    def test_no_hint_for_through(self):
        self.assertIsNone(p.fixed_hint("FFmpeg through 9.0.2 has a bug before 9.0.1", "9.0.2"))

    def test_exact_host_only(self):
        r = self.classify("ffmpeg", "8.1.3", nvd_doc(m("ffmpeg", versionEndExcluding="8.1.4")))
        self.assertEqual(r["hosts"], ["akatosh"])

    def test_not_in_closure_fails_open(self):
        r = self.classify("curl", "8.0.0", nvd_doc(m("curl")))
        self.assertEqual((r["status"], r["hosts"]), ("candidate", []))

    def test_unknown_product_is_candidate(self):
        r = self.classify("ffmpeg", "9.0.2", nvd_doc(m("other")))
        self.assertEqual((r["status"], r["range"]), ("candidate", "unknown"))


if __name__ == "__main__":
    unittest.main()
