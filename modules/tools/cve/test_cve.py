"""Offline unit tests for modules/tools/cve/cve.py."""

import argparse
import csv
import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import cve


class TriageTests(unittest.TestCase):
    def test_valid_yaml_to_csv(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            triage_path = Path(tmp) / "cve-triage.yaml"
            triage_path.write_text(
                (
                    "entries:\n"
                    "  - vuln_id: CVE-2024-9410\n"
                    "    whitelist: true\n"
                    "    package: ada\n"
                    "    version_local: 4.0.0\n"
                    "    review_comment: 'Incorrect match, with comma'\n"
                    "  - vuln_id: OSV-2024-112\n"
                    "    whitelist: false\n"
                    "    package: boost\n"
                ),
                encoding="utf-8",
            )
            data = cve.load_triage_yaml(triage_path)
            self.assertEqual(len(data.entries), 2)
            out_csv = cve.write_triage_csv(data, Path(tmp) / "manual_analysis.csv")
            with out_csv.open(encoding="utf-8", newline="") as handle:
                rows = list(csv.DictReader(handle))
            self.assertEqual(list(rows[0].keys()), list(cve.TRIAGE_CSV_COLUMNS))
            self.assertEqual(rows[0]["whitelist"], "True")
            self.assertEqual(rows[0]["review_comment"], "Incorrect match, with comma")
            self.assertEqual(rows[1]["whitelist"], "False")

    def test_rejects_unknown_field(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            triage_path = Path(tmp) / "bad.yaml"
            triage_path.write_text(
                "entries:\n  - vuln_id: CVE-2026-1\n    whitelist: true\n    bogus: x\n",
                encoding="utf-8",
            )
            with self.assertRaises(cve.CveError):
                cve.load_triage_yaml(triage_path)

    def test_rejects_non_bool_whitelist(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            triage_path = Path(tmp) / "bad.yaml"
            triage_path.write_text(
                "entries:\n  - vuln_id: CVE-2026-1\n    whitelist: 'yes'\n",
                encoding="utf-8",
            )
            with self.assertRaises(cve.CveError):
                cve.load_triage_yaml(triage_path)


class SeverityTests(unittest.TestCase):
    def test_normalize_severity(self) -> None:
        self.assertEqual(cve.normalize_severity("CRITICAL"), "critical")
        self.assertEqual(cve.normalize_severity("moderate"), "medium")
        self.assertEqual(cve.normalize_severity("9.8"), "critical")
        self.assertEqual(cve.normalize_severity(7.5), "high")
        self.assertEqual(cve.normalize_severity("5.3"), "medium")
        self.assertEqual(cve.normalize_severity("2.1"), "low")
        self.assertEqual(cve.normalize_severity(""), "unknown")
        self.assertEqual(cve.normalize_severity(None), "unknown")


class DiscoveryTests(unittest.TestCase):
    def test_channel_classification_and_grouping(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            eval_data = {
                "inputs": {
                    "nixpkgs": "/nix/store/aaa-unstable",
                    "nixpkgs-stable": "/nix/store/bbb-stable",
                },
                "nixosConfigurations": {
                    "titan": "/nix/store/bbb-stable",
                    "ixo": "/nix/store/aaa-unstable",
                    "console-vm": "/nix/store/aaa-unstable",
                },
                "packages": ["hello"],
                "devShells": ["default"],
            }
            targets = cve.build_targets_from_eval(
                repo=repo,
                flake_dir=repo,
                label_prefix="root",
                eval_data=eval_data,
                system="x86_64-linux",
            )
            by_name = {t.short_name: t for t in targets}
            self.assertEqual(by_name["titan"].input_name, "nixpkgs-stable")
            self.assertEqual(by_name["titan"].unstable_ref, cve.UNSTABLE_REF)
            self.assertEqual(by_name["titan"].group, "root-nixpkgs-stable")
            self.assertEqual(by_name["ixo"].input_name, "nixpkgs")
            self.assertEqual(by_name["ixo"].unstable_ref, "")
            self.assertEqual(
                by_name["hello"].target_attr, "packages.x86_64-linux.hello"
            )
            self.assertEqual(
                by_name["default"].target_attr, "devShells.x86_64-linux.default"
            )

            filtered = cve.filter_targets(targets, repo, only=[], exclude=["*-vm"])
            self.assertNotIn("console-vm", [t.short_name for t in filtered])
            only_titan = cve.filter_targets(targets, repo, only=["titan"], exclude=[])
            self.assertEqual([t.short_name for t in only_titan], ["titan"])

            sarif_runs = cve.plan_scan_runs(targets, sarif=True, relock=True)
            self.assertEqual(len(sarif_runs), len(targets))
            self.assertTrue(all(len(r.targets) == 1 for r in sarif_runs))

            grouped_runs = cve.plan_scan_runs(targets, sarif=False, relock=True)
            self.assertEqual(len(grouped_runs), 2)

    def test_discover_subflake_dirs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            (repo / "flakes" / "bun").mkdir(parents=True)
            (repo / "flakes" / "bun" / "flake.nix").write_text("{}", encoding="utf-8")
            (repo / "flakes" / "notes").mkdir(parents=True)
            (repo / "examples" / "demo").mkdir(parents=True)
            (repo / "examples" / "demo" / "flake.nix").write_text(
                "{}", encoding="utf-8"
            )
            found = cve.discover_subflake_dirs(repo)
            self.assertEqual([p.name for p in found], ["bun"])


class AggregationAndReportTests(unittest.TestCase):
    def _fixture_raw(self) -> dict:
        target = "nixosConfigurations.titan.config.system.build.toplevel"
        return {
            "schema_version": 2,
            "flakeref": "/repo",
            "input_name": "nixpkgs-stable",
            "unstable_ref": cve.UNSTABLE_REF,
            "scanned_targets": [["/repo", target]],
            "completed_scans": [
                ["/repo", target, "current"],
                ["/repo", target, "lock_updated"],
                ["/repo", target, "nix_unstable"],
            ],
            "errors": {},
            "comparison_state": {
                "lock_updated": {"show": True, "skip_reason": ""},
                "nix_unstable": {"show": True, "skip_reason": ""},
            },
            "evidence_findings": [
                {
                    "pintype": "current",
                    "target": target,
                    "suppressed_by_patch_evidence": True,
                }
            ],
            "scan_rows": [
                {
                    "target": target,
                    "pintype": "current",
                    "vuln_id": "CVE-2026-1001",
                    "package": "openssl",
                    "severity": "9.8",
                    "version_local": "3.6.3",
                    "whitelist": "False",
                    "url": "https://nvd.nist.gov/vuln/detail/CVE-2026-1001",
                    "whitelist_comment": "",
                },
                {
                    "target": target,
                    "pintype": "current",
                    "vuln_id": "CVE-2026-1002",
                    "package": "curl",
                    "severity": "high",
                    "version_local": "8.0.0",
                    "whitelist": "False",
                    "url": "",
                    "whitelist_comment": "",
                },
                {
                    "target": target,
                    "pintype": "lock_updated",
                    "vuln_id": "CVE-2026-1002",
                    "package": "curl",
                    "severity": "high",
                    "version_local": "8.0.0",
                    "whitelist": "False",
                },
                {
                    "target": target,
                    "pintype": "current",
                    "vuln_id": "CVE-2024-9410",
                    "package": "ada",
                    "severity": "low",
                    "version_local": "4.0.0",
                    "whitelist": "True",
                    "whitelist_comment": "false positive",
                },
            ],
        }

    def test_aggregate_render_and_exit_codes(self) -> None:
        target = "nixosConfigurations.titan.config.system.build.toplevel"
        unified = cve.aggregate_findings(
            repo=Path("/repo"),
            git_rev="abcdef1234567890",
            git_dirty=False,
            relock_enabled=True,
            triage_file="security/cve-triage.yaml",
            run_records=[
                {
                    "run_id": "root-nixpkgs-stable",
                    "group": "root-nixpkgs-stable",
                    "flakeref": "/repo",
                    "input_name": "nixpkgs-stable",
                    "unstable_ref": cve.UNSTABLE_REF,
                    "raw": self._fixture_raw(),
                    "raw_rel": "raw/root-nixpkgs-stable.json",
                    "sarif_rel": None,
                    "target_meta": {target: {"kind": "host", "short_name": "titan"}},
                }
            ],
        )
        s = unified["summary"]
        self.assertEqual(s["active_total"], 2)
        self.assertEqual(s["critical"], 1)
        self.assertEqual(s["high"], 1)
        self.assertEqual(s["fixable_by_lock_update"], 1)
        self.assertEqual(s["fixed_in_unstable"], 1)
        self.assertEqual(s["whitelisted"], 1)
        self.assertEqual(s["patched"], 1)

        md = cve.render_report_md(unified, min_severity="high")
        self.assertIn("CVE-2026-1001", md)
        self.assertIn("CVE-2026-1002", md)
        self.assertIn("details/root-nixpkgs-stable/README.md", md)
        self.assertIn("Suppressed by Nix derivation patch evidence:** 1", md)

        self.assertEqual(cve.evaluate_exit_code(unified), 0)
        self.assertEqual(cve.evaluate_exit_code(unified, fail_on="critical"), 2)
        self.assertEqual(cve.evaluate_exit_code(unified, fail_on_actionable=True), 2)

    def test_merge_sarif(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            p1 = Path(tmp) / "a.sarif"
            p2 = Path(tmp) / "b.sarif"
            p1.write_text(json.dumps({"version": "2.1.0", "runs": [{"id": 1}]}))
            p2.write_text(json.dumps({"version": "2.1.0", "runs": [{"id": 2}]}))
            out = cve.merge_sarif_files([p1, p2], Path(tmp) / "vulns.sarif")
            merged = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(len(merged["runs"]), 2)

    def test_union_planning_and_attribution(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            (repo / "flake.lock").write_text(
                json.dumps(
                    {
                        "root": "root",
                        "nodes": {"nixpkgs": {"locked": {"rev": "abc123"}}},
                    }
                ),
                encoding="utf-8",
            )
            sub_dir = repo / "flakes" / "bun"
            sub_dir.mkdir(parents=True)
            (sub_dir / "flake.lock").write_text(
                json.dumps(
                    {
                        "root": "root",
                        "nodes": {
                            "root": {"inputs": {"nixpkgs": "nixpkgs"}},
                            "nixpkgs": {"locked": {"rev": "abc123"}},
                        },
                    }
                ),
                encoding="utf-8",
            )
            discovered = [
                cve.TargetSpec(
                    group="root-nixpkgs-stable",
                    flakeref=str(repo),
                    flake_dir=repo,
                    sarif_location="flake.nix",
                    input_name="nixpkgs-stable",
                    unstable_ref=cve.UNSTABLE_REF,
                    kind="host",
                    short_name="titan",
                    target_attr="nixosConfigurations.titan.config.system.build.toplevel",
                ),
                cve.TargetSpec(
                    group="root-nixpkgs",
                    flakeref=str(repo),
                    flake_dir=repo,
                    sarif_location="flake.nix",
                    input_name="nixpkgs",
                    unstable_ref="",
                    kind="host",
                    short_name="ixo",
                    target_attr="nixosConfigurations.ixo.config.system.build.toplevel",
                ),
                cve.TargetSpec(
                    group="flakes-bun",
                    flakeref=str(sub_dir),
                    flake_dir=sub_dir,
                    sarif_location="flakes/bun/flake.nix",
                    input_name="nixpkgs",
                    unstable_ref="",
                    kind="devShell",
                    short_name="default",
                    target_attr="devShells.x86_64-linux.default",
                ),
            ]
            planned, members_by_attr = cve.plan_union_targets(
                repo, "x86_64-linux", ["nixpkgs", "nixpkgs-stable"], discovered
            )
            self.assertEqual(len(planned), 2)
            self.assertTrue(all(t.kind == "union" for t in planned))
            self.assertEqual(
                len(
                    members_by_attr["legacyPackages.x86_64-linux.cve-closures.nixpkgs"]
                ),
                2,
            )

            union_target = "legacyPackages.x86_64-linux.cve-closures.nixpkgs"
            raw = {
                "schema_version": 2,
                "flakeref": str(repo),
                "input_name": "nixpkgs",
                "unstable_ref": "",
                "scanned_targets": [[str(repo), union_target]],
                "completed_scans": [[str(repo), union_target, "current"]],
                "errors": {},
                "comparison_state": {},
                "evidence_findings": [],
                "component_evidence": [
                    {
                        "pintype": "current",
                        "target": union_target,
                        "finding_id": "fid-1",
                        "drv_path": "/nix/store/aaa-openssl.drv",
                    }
                ],
                "scan_rows": [
                    {
                        "target": union_target,
                        "pintype": "current",
                        "finding_id": "fid-1",
                        "vuln_id": "CVE-2026-9999",
                        "package": "openssl",
                        "severity": "critical",
                        "version_local": "3.0.0",
                        "whitelist": "False",
                    }
                ],
            }
            unified = cve.aggregate_findings(
                repo=repo,
                git_rev="abc123",
                git_dirty=False,
                relock_enabled=False,
                triage_file=None,
                scan_strategy="union",
                run_records=[
                    {
                        "run_id": "union-nixpkgs",
                        "group": "union-nixpkgs",
                        "flakeref": str(repo),
                        "input_name": "nixpkgs",
                        "unstable_ref": "",
                        "raw": raw,
                        "raw_rel": "raw/union-nixpkgs.json",
                        "sarif_rel": None,
                        "member_labels": ["ixo", "flakes/bun:default"],
                        "drv_to_members": {
                            "/nix/store/aaa-openssl.drv": {"ixo", "flakes/bun:default"}
                        },
                        "target_meta": {
                            union_target: {
                                "kind": "union",
                                "short_name": "nixpkgs (all unstable + flakes/*)",
                                "label": "nixpkgs",
                            }
                        },
                    }
                ],
            )
            self.assertEqual(
                unified["findings"][0]["affected_targets"],
                ["flakes/bun:default", "ixo"],
            )
            self.assertEqual(unified["affected_targets"]["ixo"]["critical"], 1)
            md = cve.render_report_md(unified)
            self.assertIn("By Affected Machine / Output", md)
            self.assertIn("`flakes/bun:default`", md)
            self.assertIn("`ixo`", md)


class TokenFailFastTests(unittest.TestCase):
    def test_report_fails_fast_without_gh_token(self) -> None:
        args = argparse.Namespace(
            repo=Path("."),
            out=None,
            nixprs=True,
            no_nixprs=False,
            no_nixtracker=False,
            nixprs_include_linux=False,
            nixprs_exclude_package=[],
            min_severity="unknown",
            verbose=1,
        )
        stderr = io.StringIO()
        with (
            mock.patch.dict(os.environ, {}, clear=True),
            mock.patch("sys.stderr", stderr),
            self.assertRaises(cve.CveError),
        ):
            cve.run_report_phase(args)
        self.assertIn("GH_TOKEN", stderr.getvalue())
        self.assertIn("--nixprs", stderr.getvalue())

    def test_nixprs_defaults_and_excludes(self) -> None:
        default_args = argparse.Namespace(nixprs=False, no_nixprs=False)
        self.assertFalse(cve.resolve_nixprs_enabled(default_args))
        override_args = argparse.Namespace(nixprs=True, no_nixprs=True)
        self.assertFalse(cve.resolve_nixprs_enabled(override_args))
        enabled_args = argparse.Namespace(nixprs=True, no_nixprs=False)
        self.assertTrue(cve.resolve_nixprs_enabled(enabled_args))

        self.assertEqual(
            cve.resolve_nixprs_exclude_packages(
                argparse.Namespace(
                    nixprs_include_linux=False,
                    nixprs_exclude_package=["ffmpeg", "linux"],
                )
            ),
            ["linux", "ffmpeg"],
        )
        self.assertEqual(
            cve.resolve_nixprs_exclude_packages(
                argparse.Namespace(
                    nixprs_include_linux=True, nixprs_exclude_package=["ffmpeg"]
                )
            ),
            ["ffmpeg"],
        )

    def test_resolve_github_token_fallback(self) -> None:
        self.assertEqual(cve.resolve_github_token({"GH_TOKEN": "a"}), "a")
        self.assertEqual(cve.resolve_github_token({"GITHUB_TOKEN": "b"}), "b")
        self.assertEqual(cve.resolve_github_token({}), "")


if __name__ == "__main__":
    unittest.main()
