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

    def test_ffmpeg_end_excluding_pinned_is_out(self):
        r = self.classify("ffmpeg", "9.0.2", nvd_doc(m("ffmpeg", versionEndExcluding="9.0.2")))
        self.assertEqual(r["status"], "suppress")

    def test_ffmpeg_through_includes_pinned(self):
        r = self.classify("ffmpeg", "9.0.2", nvd_doc(m("ffmpeg", versionEndIncluding="9.0.2")))
        self.assertEqual((r["status"], r["hosts"]), ("candidate", ["akatosh", "mara"]))

    def test_prose_fix_suppresses_when_cpe_lags(self):
        doc = nvd_doc(m("ffmpeg", versionEndIncluding="9.0.2"))
        doc["vulnerabilities"][0]["cve"]["descriptions"] = [{"lang": "en", "value": "FFmpeg before 8.1.3 and 9.x before 9.0.2 has a bug"}]
        r = self.classify("ffmpeg", "9.0.2", doc)
        self.assertEqual(r["status"], "suppress")
        self.assertIn("fixed before 9.0.2", r["reason"])

    def test_no_hint_for_through(self):
        self.assertIsNone(p.fixed_hint("FFmpeg through 9.0.2 has a bug before 9.0.1", "9.0.2"))

    def test_exact_host_only(self):
        r = self.classify("ffmpeg", "8.1.3", nvd_doc(m("ffmpeg", versionEndExcluding="8.1.4")))
        self.assertEqual(r["hosts"], ["akatosh"])

    def test_not_in_closure(self):
        r = self.classify("curl", "8.0.0", nvd_doc(m("curl")))
        self.assertEqual((r["status"], r["hosts"]), ("suppress", []))

    def test_unknown_product_is_candidate(self):
        r = self.classify("ffmpeg", "9.0.2", nvd_doc(m("other")))
        self.assertEqual((r["status"], r["range"]), ("candidate", "unknown"))


if __name__ == "__main__":
    unittest.main()
