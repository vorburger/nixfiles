"""Offline unit tests for modules/services/_cve-report-api.py."""

import importlib.util
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any

_API_PATH = Path(
    os.environ.get(
        "CVE_REPORT_API_PATH",
        str(Path(__file__).resolve().parents[2] / "services" / "_cve-report-api.py"),
    )
)


def _load_api_module() -> Any:
    spec = importlib.util.spec_from_file_location("cve_report_api", _API_PATH)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = mod
    spec.loader.exec_module(mod)
    return mod


api = _load_api_module()


class CveReportApiTests(unittest.TestCase):
    def test_missing_latest_returns_empty_dataset(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            ds = api.load_dataset(Path(tmp))
            self.assertEqual(ds["rows"], [])
            self.assertEqual(ds["targets"], [])

    def test_dedup_enrichment_and_filtering(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp)
            run_dir = state / "runs" / "2026-12-22"
            details_dir = run_dir / "details" / "union-nixpkgs-stable"
            details_dir.mkdir(parents=True)
            (state / "latest").symlink_to(run_dir)

            findings = {
                "generated_at": "2026-12-22T04:00:00Z",
                "affected_targets": {
                    "titan": {},
                    "ixo": {},
                    "flakes/bun:default": {},
                    "pkg:hello": {},
                },
                "findings": [
                    {
                        "group": "union-nixpkgs-stable",
                        "vuln_id": "CVE-2026-133557",
                        "package": "unbound",
                        "version": "1.26.2",
                        "severity": "critical",
                        "severity_raw": "9.3",
                        "actionability": "unfixed_upstream",
                        "whitelisted": False,
                        "affected_targets": ["titan"],
                        "url": "https://nvd.nist.gov/vuln/detail/CVE-2026-133557",
                    },
                    {
                        "group": "union-nixpkgs",
                        "vuln_id": "CVE-2026-133557",
                        "package": "unbound",
                        "version": "1.26.2",
                        "severity": "high",
                        "severity_raw": "8.8",
                        "actionability": "fixable_by_lock_update",
                        "whitelisted": False,
                        "affected_targets": ["ixo", "flakes/bun:default"],
                        "url": "",
                    },
                    {
                        "group": "union-nixpkgs-stable",
                        "vuln_id": "CVE-2026-31501",
                        "package": "linux",
                        "version": "6.18.69",
                        "severity": "critical",
                        "severity_raw": "9.8",
                        "actionability": "unfixed_upstream",
                        "whitelisted": False,
                        "affected_targets": ["titan"],
                        "url": "",
                    },
                    {
                        "group": "union-nixpkgs-stable",
                        "vuln_id": "CVE-2021-28794",
                        "package": "shellcheck",
                        "version": "0.11.0",
                        "severity": "critical",
                        "severity_raw": "9.8",
                        "actionability": "unfixed_upstream",
                        "whitelisted": True,
                        "affected_targets": ["titan"],
                        "url": "",
                    },
                ],
            }
            (run_dir / "findings.json").write_text(
                json.dumps(findings), encoding="utf-8"
            )

            sarif = {
                "version": "2.1.0",
                "runs": [
                    {
                        "tool": {
                            "driver": {
                                "rules": [
                                    {
                                        "id": "CVE-2026-133557",
                                        "shortDescription": {"text": "CVE-2026-133557"},
                                        "fullDescription": {
                                            "text": "Unbound DNS resolver overflow."
                                        },
                                        "helpUri": "https://nvd.nist.gov/vuln/detail/CVE-2026-133557",
                                    }
                                ]
                            }
                        },
                        "results": [
                            {
                                "ruleId": "CVE-2026-133557",
                                "message": {
                                    "text": "CVE-2026-133557 affects unbound 1.26.2. Detected by: grype. Fixed versions reported by scanners: 1.26.3."
                                },
                                "properties": {
                                    "package": "unbound",
                                    "sources": ["grype"],
                                },
                            }
                        ],
                    }
                ],
            }
            (run_dir / "vulns.sarif").write_text(json.dumps(sarif), encoding="utf-8")

            (details_dir / "report.md").write_text(
                "| [CVE-2026-133557](https://nvd.nist.gov/vuln/detail/CVE-2026-133557) | unbound | 9.3 | 1.26.2 | 1.26.2 | nixpkgs-stable | *[PR](https://github.com/NixOS/nixpkgs/pull/599935), [PR](https://github.com/NixOS/nixpkgs/pull/600001), [TRACKER](https://tracker.security.nixos.org/issues/NIXPKGS-2026-9999)* |\n",
                encoding="utf-8",
            )

            ds = api.load_dataset(state)
            self.assertEqual(len(ds["rows"]), 3)
            self.assertEqual(
                [t["kind"] for t in ds["targets"]],
                ["flake", "host", "package", "host"],
            )

            active = api.filter_rows(ds["rows"], {"scope": ["userspace"]})
            self.assertEqual(len(active), 1)
            row = active[0]
            self.assertEqual(row["vuln_id"], "CVE-2026-133557")
            self.assertEqual(row["severity"], "critical")
            self.assertEqual(row["cvss"], 9.3)
            self.assertEqual(row["actionability"], "fixable_by_lock_update")
            self.assertEqual(row["fixed_versions"], "1.26.3")
            self.assertEqual(row["scanners"], "grype")
            self.assertEqual(row["targets"], "flakes/bun:default, ixo, titan")
            self.assertEqual(row["description"], "Unbound DNS resolver overflow.")
            self.assertEqual(
                row["pr_url"],
                "https://github.com/NixOS/nixpkgs/pulls?q=is%3Apr+CVE-2026-133557",
            )
            self.assertEqual(row["pr_label"], "Search PRs")
            self.assertEqual(
                row["tracker_url"],
                "https://tracker.security.nixos.org/issues/NIXPKGS-2026-9999",
            )
            self.assertEqual(row["tracker_label"], "Tracker")

            self.assertEqual(
                len(api.filter_rows(ds["rows"], {"severity": ["$__all"]})), 2
            )
            self.assertEqual(len(api.filter_rows(ds["rows"], {"scope": ["kernel"]})), 1)
            self.assertEqual(
                len(api.filter_rows(ds["rows"], {"target_kind": ["flake"]})), 1
            )
            self.assertEqual(
                len(api.filter_rows(ds["rows"], {"q": ["resolver overflow"]})), 1
            )
            self.assertEqual(
                len(api.filter_rows(ds["rows"], {"whitelisted": ["true"]})), 1
            )
            self.assertEqual(
                len(api.filter_rows(ds["rows"], {"whitelisted": ["all"]})), 3
            )


if __name__ == "__main__":
    unittest.main()
