import unittest
from pathlib import Path
from unittest.mock import patch

from tools import vendor_security as audit


class VendorAuditTests(unittest.TestCase):
    def test_unclassified_pin(self):
        manifest = Path("build.zig.zon").read_text().replace(".libuv =", ".new_dependency =")
        with self.assertRaisesRegex(ValueError, "Unclassified dependency"):
            audit.read_pins(manifest)

    def test_branch_specific_range(self):
        match = dict(criteria="cpe:2.3:a:arm:mbed_tls:*:*:*:*:*:*:*:*", vulnerable=True,
                     versionStartIncluding="4.1.0", versionEndExcluding="4.1.2")
        for version, expected in [("4.0.9", False), ("4.1.1", True), ("4.1.2", False), ("4.2.0", False)]:
            self.assertEqual(audit.matches_product(match, "arm:mbed_tls", version), expected)

    def test_fixed_release_must_be_published_and_clear(self):
        project = audit.PROJECTS["libuv"]
        cve = "CVE-2026-12345"
        evidence = {
            "1.0.0": ({cve: {"1.0.1", "1.0.2", "1.0.3"}}, {}),
            "1.0.2": ({cve: set()}, {}),
            "1.0.3": ({}, {}),
        }
        with patch.object(audit, "advisory_evidence", side_effect=lambda _, version: evidence[version]), \
                patch.object(audit, "release_versions", return_value=["1.0.2", "1.0.3"]):
            self.assertEqual(audit.scan(project, "1.0.0"), {cve: "1.0.3"})

    def test_issue_lifecycle(self):
        pins = {"libuv": "1.0.0"}
        cve = "CVE-2026-12345"
        findings = {"libuv": {cve: "1.0.1"}}
        method, _, body = next(audit.issue_changes("issues", [], pins, findings))
        self.assertEqual(method, "POST")
        issue = dict(body, number=2, user={"login": "github-actions[bot]"})
        self.assertEqual(list(audit.issue_changes("issues", [issue], pins, findings)), [])
        findings["libuv"][cve] = None
        self.assertEqual(list(audit.issue_changes("issues", [], pins, findings)), [])
        findings["libuv"].clear()
        with patch.object(audit, "contains_fix", return_value=False):
            self.assertEqual(list(audit.issue_changes("issues", [issue], pins, findings)), [])
        pins["libuv"] = "1.0.2"
        with patch.object(audit, "contains_fix", return_value=True):
            method, _, change = next(audit.issue_changes("issues", [issue], pins, findings))
        self.assertEqual((method, change["state"]), ("PATCH", "closed"))
        self.assertIn("1.0.2", change["body"])

    def test_incomplete_scan_never_writes(self):
        with patch.object(audit, "report"), patch.object(audit, "bundled_crypto_version", return_value="1.1.2"), \
                patch.object(audit, "scan", side_effect=TimeoutError), \
                patch.object(audit, "request") as request, self.assertRaises(TimeoutError):
            audit.main([])
        request.assert_not_called()
