"""Offline unit tests for modules/tools/cve/cve.py."""

import argparse
import base64
import csv
import gzip
import io
import json
import os
import sys
import tempfile
import unittest
import urllib.error
from pathlib import Path
from typing import Self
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

    def test_lock_unchanged_classifies_as_unfixed_upstream(self) -> None:
        target = "legacyPackages.x86_64-linux.cve-closures.nixpkgs"
        raw = {
            "schema_version": 2,
            "flakeref": "/repo",
            "input_name": "nixpkgs",
            "unstable_ref": "",
            "scanned_targets": [["/repo", target]],
            "completed_scans": [["/repo", target, "current"]],
            "errors": {},
            "comparison_state": {
                "lock_updated": {
                    "show": False,
                    "skip_reason": "Skipped upstream comparison: updating `nixpkgs` did not change `flake.lock`.",
                },
                "nix_unstable": {"show": False, "skip_reason": ""},
            },
            "evidence_findings": [],
            "scan_rows": [
                {
                    "target": target,
                    "pintype": "current",
                    "vuln_id": "CVE-2026-2001",
                    "package": "openssl",
                    "severity": "critical",
                    "version_local": "3.0.0",
                    "whitelist": "False",
                }
            ],
        }
        unified = cve.aggregate_findings(
            repo=Path("/repo"),
            git_rev="abc123",
            git_dirty=False,
            relock_enabled=True,
            triage_file=None,
            run_records=[
                {
                    "run_id": "union-nixpkgs",
                    "group": "union-nixpkgs",
                    "flakeref": "/repo",
                    "input_name": "nixpkgs",
                    "unstable_ref": "",
                    "raw": raw,
                    "raw_rel": "raw/union-nixpkgs.json",
                    "sarif_rel": None,
                    "target_meta": {target: {"kind": "union", "short_name": "nixpkgs"}},
                }
            ],
        )
        self.assertEqual(unified["findings"][0]["actionability"], "unfixed_upstream")
        self.assertEqual(unified["summary"]["unfixed_upstream"], 1)
        self.assertEqual(unified["summary"]["actionability_unknown"], 0)

    def test_resolve_member_drvs_fast_path_and_fallback(self) -> None:
        repo = Path("/repo")
        sub_dir = repo / "flakes" / "lychee"
        members = [
            cve.TargetSpec(
                group="flakes-lychee",
                flakeref=str(sub_dir),
                flake_dir=sub_dir,
                sarif_location="flakes/lychee/flake.nix",
                input_name="nixpkgs",
                unstable_ref="",
                kind="package",
                short_name="default",
                target_attr="packages.x86_64-linux.default",
            ),
            cve.TargetSpec(
                group="flakes-lychee",
                flakeref=str(sub_dir),
                flake_dir=sub_dir,
                sarif_location="flakes/lychee/flake.nix",
                input_name="nixpkgs",
                unstable_ref="",
                kind="devShell",
                short_name="default",
                target_attr="devShells.x86_64-linux.default",
            ),
        ]

        fast_dict_proc = mock.Mock(
            returncode=0,
            stdout=json.dumps({"flakes/lychee:default": "/nix/store/aaa-lychee.drv"}),
            stderr="",
        )
        with mock.patch("subprocess.run", return_value=fast_dict_proc) as run_mock:
            res = cve._resolve_member_drvs(
                repo, "x86_64-linux", members, channel="nixpkgs"
            )
        self.assertEqual(res, [("flakes/lychee:default", "/nix/store/aaa-lychee.drv")])
        self.assertEqual(run_mock.call_count, 1)
        self.assertIn("cve-closure-members", run_mock.call_args.args[0][-1])

        fast_list_proc = mock.Mock(
            returncode=0,
            stdout=json.dumps(
                [
                    {
                        "name": "flakes/lychee:default",
                        "drvPath": "/nix/store/pkg-lychee.drv",
                    },
                    {
                        "name": "flakes/lychee:default",
                        "drvPath": "/nix/store/shell-lychee.drv",
                    },
                ]
            ),
            stderr="",
        )
        with mock.patch("subprocess.run", return_value=fast_list_proc):
            res = cve._resolve_member_drvs(
                repo, "x86_64-linux", members, channel="nixpkgs"
            )
        self.assertEqual(
            res,
            [
                ("flakes/lychee:default", "/nix/store/pkg-lychee.drv"),
                ("flakes/lychee:default", "/nix/store/shell-lychee.drv"),
            ],
        )

        fail_fast = mock.Mock(returncode=1, stdout="", stderr="missing attr")
        ok_fallback = mock.Mock(
            returncode=0,
            stdout=json.dumps(
                [
                    {
                        "label": "flakes/lychee:default",
                        "drv": "/nix/store/pkg-lychee.drv",
                    },
                    {
                        "label": "flakes/lychee:default",
                        "drv": "/nix/store/shell-lychee.drv",
                    },
                ]
            ),
            stderr="",
        )
        with mock.patch(
            "subprocess.run", side_effect=[fail_fast, ok_fallback]
        ) as run_mock:
            res = cve._resolve_member_drvs(
                repo, "x86_64-linux", members, channel="nixpkgs"
            )
        self.assertEqual(
            res,
            [
                ("flakes/lychee:default", "/nix/store/pkg-lychee.drv"),
                ("flakes/lychee:default", "/nix/store/shell-lychee.drv"),
            ],
        )
        self.assertEqual(run_mock.call_count, 2)
        fallback_expr = run_mock.call_args_list[1].args[0][-1]
        self.assertIn('import (/. + "/repo/flakes/lychee/flake.nix")', fallback_expr)
        self.assertNotIn('import "/repo/flakes/lychee/flake.nix"', fallback_expr)
        self.assertIn('{ label = "flakes/lychee:default";', fallback_expr)
        self.assertNotIn('"flakes/lychee:default" =', fallback_expr)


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


class _FakeHttpResponse:
    def __init__(self, status: int, body: dict[str, object]) -> None:
        self.status = status
        self._data = json.dumps(body).encode("utf-8")

    def read(self) -> bytes:
        return self._data

    def getcode(self) -> int:
        return self.status

    def __enter__(self) -> Self:
        return self

    def __exit__(self, *args: object) -> None:
        return None


def _make_http_error(
    url: str,
    code: int,
    body: dict[str, object],
    headers: dict[str, str] | None = None,
) -> urllib.error.HTTPError:
    return urllib.error.HTTPError(
        url=url,
        code=code,
        msg=f"HTTP {code}",
        hdrs=headers or {},  # type: ignore[arg-type]
        fp=io.BytesIO(json.dumps(body).encode("utf-8")),
    )


class SarifEnrichmentTests(unittest.TestCase):
    def test_category_ids_and_disambiguation(self) -> None:
        counts = {"union-nixpkgs": 1, "union-nixpkgs-stable": 1, "root-nixpkgs": 2}
        self.assertEqual(
            cve.sarif_category_id("union-nixpkgs", "union-nixpkgs", counts),
            "nixfiles-cve/nixpkgs/",
        )
        self.assertEqual(
            cve.sarif_category_id(
                "union-nixpkgs-stable", "union-nixpkgs-stable", counts
            ),
            "nixfiles-cve/nixpkgs-stable/",
        )
        self.assertEqual(
            cve.sarif_category_id("root-nixpkgs", "root-nixpkgs__host-ixo", counts),
            "nixfiles-cve/root-nixpkgs__host-ixo/",
        )

    def test_merge_and_enrich_sarif_runs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out_dir = Path(tmp)
            raw_dir = out_dir / "raw"
            raw_dir.mkdir()
            sarif_doc = {
                "version": "2.1.0",
                "runs": [
                    {
                        "tool": {
                            "driver": {
                                "name": "vulnxscan",
                                "rules": [{"id": "CVE-2026-1001"}],
                            }
                        },
                        "results": [
                            {
                                "ruleId": "CVE-2026-1001",
                                "ruleIndex": 0,
                                "level": "error",
                                "message": {
                                    "text": "CVE-2026-1001 affects openssl 3.0.1."
                                },
                                "partialFingerprints": {
                                    "primaryLocationLineHash": "abc123",
                                    "vulnxscan/v1": "abc123",
                                },
                                "locations": [
                                    {
                                        "physicalLocation": {
                                            "artifactLocation": {"uri": "flake.nix"}
                                        }
                                    }
                                ],
                                "properties": {
                                    "package": "openssl",
                                    "version": "3.0.1",
                                    "severity": "critical",
                                },
                            }
                        ],
                    }
                ],
            }
            sarif_stable = raw_dir / "union-nixpkgs-stable.sarif"
            sarif_unstable = raw_dir / "union-nixpkgs.sarif"
            sarif_stable.write_text(json.dumps(sarif_doc), encoding="utf-8")
            sarif_unstable.write_text(json.dumps(sarif_doc), encoding="utf-8")

            run_records = [
                {
                    "run_id": "union-nixpkgs-stable",
                    "group": "union-nixpkgs-stable",
                    "input_name": "nixpkgs-stable",
                    "sarif_rel": "raw/union-nixpkgs-stable.sarif",
                },
                {
                    "run_id": "union-nixpkgs",
                    "group": "union-nixpkgs",
                    "input_name": "nixpkgs",
                    "sarif_rel": "raw/union-nixpkgs.sarif",
                },
            ]
            unified = {
                "findings": [
                    {
                        "run_id": "union-nixpkgs-stable",
                        "vuln_id": "CVE-2026-1001",
                        "package": "openssl",
                        "version": "3.0.1",
                        "affected_targets": ["titan", "titan-rescue"],
                        "actionability": "fixed_in_unstable",
                    },
                    {
                        "run_id": "union-nixpkgs",
                        "vuln_id": "CVE-2026-1001",
                        "package": "openssl",
                        "version": "3.0.1",
                        "affected_targets": [f"host-{i}" for i in range(12)],
                        "actionability": "fixable_by_lock_update",
                    },
                ]
            }

            out_path = cve.merge_sarif_files(
                [sarif_stable, sarif_unstable],
                out_dir / "vulns.sarif",
                run_records=run_records,
                unified=unified,
            )
            merged = json.loads(out_path.read_text(encoding="utf-8"))
            self.assertEqual(len(merged["runs"]), 2)

            r_stable = merged["runs"][0]
            self.assertEqual(
                r_stable["automationDetails"]["id"], "nixfiles-cve/nixpkgs-stable/"
            )
            res_stable = r_stable["results"][0]
            self.assertEqual(
                res_stable["locations"][0]["physicalLocation"]["region"],
                {"startLine": 1},
            )
            self.assertEqual(
                res_stable["partialFingerprints"]["primaryLocationLineHash"], "abc123"
            )
            self.assertEqual(
                res_stable["properties"]["affectedTargets"], ["titan", "titan-rescue"]
            )
            self.assertEqual(
                res_stable["properties"]["actionability"], "fixed_in_unstable"
            )
            self.assertEqual(res_stable["properties"]["channel"], "nixpkgs-stable")
            self.assertIn(
                "Affected: titan, titan-rescue.", res_stable["message"]["text"]
            )
            self.assertIn(
                "Actionability: fixed in nixos-unstable.", res_stable["message"]["text"]
            )

            r_unstable = merged["runs"][1]
            self.assertEqual(
                r_unstable["automationDetails"]["id"], "nixfiles-cve/nixpkgs/"
            )
            res_unstable = r_unstable["results"][0]
            self.assertIn("(+2 more)", res_unstable["message"]["text"])
            self.assertIn(
                "Actionability: fixable by nix flake update.",
                res_unstable["message"]["text"],
            )


class SarifFilterAndBatchTests(unittest.TestCase):
    def test_filter_prunes_rules_remaps_indices_and_keeps_empty_runs(self) -> None:
        sarif = {
            "version": "2.1.0",
            "runs": [
                {
                    "automationDetails": {"id": "nixfiles-cve/nixpkgs/"},
                    "tool": {
                        "driver": {
                            "name": "vulnxscan",
                            "rules": [
                                {"id": "CVE-LOW"},
                                {"id": "CVE-LINUX"},
                                {"id": "CVE-HIGH"},
                            ],
                        }
                    },
                    "results": [
                        {
                            "ruleId": "CVE-LOW",
                            "ruleIndex": 0,
                            "level": "note",
                            "properties": {"package": "foo", "severity": "low"},
                        },
                        {
                            "ruleId": "CVE-LINUX",
                            "ruleIndex": 1,
                            "level": "error",
                            "properties": {"package": "linux", "severity": "critical"},
                        },
                        {
                            "ruleId": "CVE-HIGH",
                            "ruleIndex": 2,
                            "level": "error",
                            "properties": {"package": "curl", "severity": "high"},
                        },
                    ],
                },
                {
                    "automationDetails": {"id": "nixfiles-cve/nixpkgs-stable/"},
                    "tool": {
                        "driver": {
                            "name": "vulnxscan",
                            "rules": [{"id": "CVE-LOW"}],
                        }
                    },
                    "results": [
                        {
                            "ruleId": "CVE-LOW",
                            "ruleIndex": 0,
                            "level": "note",
                            "properties": {"package": "bar", "severity": "low"},
                        }
                    ],
                },
            ],
        }

        filtered = cve.filter_sarif_document(
            sarif, min_severity="high", exclude_packages=["linux"]
        )
        # Original input must not be mutated.
        self.assertEqual(len(sarif["runs"][0]["results"]), 3)

        r0 = filtered["runs"][0]
        self.assertEqual([r["id"] for r in r0["tool"]["driver"]["rules"]], ["CVE-HIGH"])
        self.assertEqual(len(r0["results"]), 1)
        self.assertEqual(r0["results"][0]["ruleId"], "CVE-HIGH")
        self.assertEqual(r0["results"][0]["ruleIndex"], 0)

        # Empty run preserved with category so GitHub closes stale alerts.
        r1 = filtered["runs"][1]
        self.assertEqual(r1["automationDetails"]["id"], "nixfiles-cve/nixpkgs-stable/")
        self.assertEqual(r1["results"], [])
        self.assertEqual(r1["tool"]["driver"]["rules"], [])

    def test_prepare_batches_splits_by_run_count_and_size(self) -> None:
        sarif = {
            "version": "2.1.0",
            "runs": [
                {
                    "automationDetails": {"id": f"nixfiles-cve/run-{i}/"},
                    "tool": {"driver": {"name": "vulnxscan", "rules": []}},
                    "results": [
                        {
                            "ruleId": f"CVE-{i}",
                            "message": {
                                "text": "".join(
                                    f"{(i * 37 + j * 13) % 97:02x}" for j in range(120)
                                )
                            },
                        }
                    ],
                }
                for i in range(5)
            ],
        }
        by_runs = cve.prepare_sarif_batches(sarif, max_runs=2, max_gzip_bytes=100_000)
        self.assertEqual(len(by_runs), 3)
        self.assertEqual([len(doc["runs"]) for doc, _ in by_runs], [2, 2, 1])

        single_gz = max(
            len(cve.encode_sarif_gzip(cve._make_sarif_envelope(sarif, [run])))
            for run in sarif["runs"]
        )
        by_size = cve.prepare_sarif_batches(
            sarif, max_runs=20, max_gzip_bytes=single_gz + 10
        )
        self.assertGreater(len(by_size), 1)
        for doc, gz in by_size:
            self.assertLessEqual(len(gz), single_gz + 10)
            decoded = json.loads(gzip.decompress(gz).decode("utf-8"))
            self.assertEqual(len(decoded["runs"]), len(doc["runs"]))

    def test_prepare_batches_enforces_limits(self) -> None:
        soft_sarif = {
            "version": "2.1.0",
            "runs": [
                {
                    "automationDetails": {"id": "nixfiles-cve/nixpkgs/"},
                    "tool": {"driver": {"name": "vulnxscan", "rules": []}},
                    "results": [
                        {"ruleId": f"CVE-{i}"}
                        for i in range(cve.GITHUB_SARIF_SOFT_MAX_RESULTS + 1)
                    ],
                }
            ],
        }
        stderr = io.StringIO()
        with mock.patch("sys.stderr", stderr):
            batches = cve.prepare_sarif_batches(soft_sarif)
        self.assertEqual(len(batches), 1)
        self.assertIn("soft limit", stderr.getvalue())

        hard_sarif = {
            "version": "2.1.0",
            "runs": [
                {
                    "automationDetails": {"id": "nixfiles-cve/nixpkgs/"},
                    "tool": {"driver": {"name": "vulnxscan", "rules": []}},
                    "results": [
                        {"ruleId": f"CVE-{i}"}
                        for i in range(cve.GITHUB_SARIF_HARD_MAX_RESULTS + 1)
                    ],
                }
            ],
        }
        with self.assertRaises(cve.CveError) as ctx:
            cve.prepare_sarif_batches(hard_sarif)
        self.assertIn("hard limit", str(ctx.exception))


class GithubUploadTests(unittest.TestCase):
    def test_parse_github_repo_formats(self) -> None:
        cases = (
            "vorburger/nixfiles",
            "https://github.com/vorburger/nixfiles",
            "https://github.com/vorburger/nixfiles.git",
            "https://github.com/vorburger/nixfiles/",
            "ssh://git@github.com/vorburger/nixfiles.git",
            "git@github.com:vorburger/nixfiles.git",
        )
        for raw in cases:
            with self.subTest(raw=raw):
                self.assertEqual(cve.parse_github_repo(raw), "vorburger/nixfiles")
        for bad in ("", "https://gitlab.com/a/b", "onlyone", "a/b/c"):
            with self.subTest(bad=bad), self.assertRaises(cve.CveError):
                cve.parse_github_repo(bad)

    def test_dirty_tree_rejected_and_dry_run_skips_token(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out_dir = Path(tmp)
            sarif = {
                "version": "2.1.0",
                "runs": [
                    {
                        "automationDetails": {"id": "nixfiles-cve/flakes-bun/"},
                        "tool": {"driver": {"name": "vulnxscan", "rules": []}},
                        "results": [],
                    }
                ],
            }
            (out_dir / "vulns.sarif").write_text(json.dumps(sarif), encoding="utf-8")
            (out_dir / "findings.json").write_text(
                json.dumps(
                    {
                        "git_rev": "a" * 40,
                        "git_dirty": True,
                        "generated_at": "2026-12-20T01:00:00Z",
                    }
                ),
                encoding="utf-8",
            )
            base_args = {
                "repo": out_dir,
                "out": out_dir,
                "sarif_file": None,
                "github_repo": "vorburger/nixfiles",
                "ref": "refs/heads/main",
                "commit_sha": None,
                "min_severity": "unknown",
                "exclude_package": [],
                "allow_dirty": False,
                "dry_run": True,
                "no_wait": False,
                "wait_timeout": 30,
            }
            with self.assertRaises(cve.CveError) as ctx:
                cve.run_upload_phase(argparse.Namespace(**base_args))
            self.assertIn("dirty", str(ctx.exception))

            dry_args = argparse.Namespace(**{**base_args, "allow_dirty": True})
            with (
                mock.patch.dict(os.environ, {}, clear=True),
                mock.patch("urllib.request.urlopen") as mock_urlopen,
            ):
                summary = cve.run_upload_phase(dry_args)
            mock_urlopen.assert_not_called()
            self.assertEqual(summary["github_repo"], "vorburger/nixfiles")
            self.assertEqual(summary["batches"], 1)
            self.assertEqual(
                summary["categories"][0]["category"], "nixfiles-cve/flakes-bun/"
            )

    def test_upload_happy_path_polls_until_complete(self) -> None:
        captured_requests: list[object] = []
        sarif = {
            "version": "2.1.0",
            "runs": [
                {
                    "automationDetails": {"id": "nixfiles-cve/nixpkgs/"},
                    "tool": {"driver": {"name": "vulnxscan", "rules": []}},
                    "results": [],
                }
            ],
        }
        gz = cve.encode_sarif_gzip(sarif)
        responses = [
            _FakeHttpResponse(
                202,
                {
                    "id": "sarif-123",
                    "url": "https://api.github.com/repos/vorburger/nixfiles/code-scanning/sarifs/sarif-123",
                },
            ),
            _FakeHttpResponse(200, {"processing_status": "pending"}),
            _FakeHttpResponse(
                200,
                {
                    "processing_status": "complete",
                    "analyses_url": "https://api.github.com/repos/vorburger/nixfiles/code-scanning/analyses",
                },
            ),
        ]

        def fake_urlopen(req: object, timeout: int = 60) -> _FakeHttpResponse:
            captured_requests.append(req)
            return responses.pop(0)

        with mock.patch("urllib.request.urlopen", side_effect=fake_urlopen):
            res = cve.upload_sarif_batch(
                api_base="https://api.github.com",
                github_repo="vorburger/nixfiles",
                commit_sha="b" * 40,
                ref="refs/heads/main",
                started_at="2026-12-20T01:00:00Z",
                gz_payload=gz,
                token="github_pat_test",
                wait=True,
                wait_timeout=60,
                sleep_fn=lambda _: None,
            )

        self.assertEqual(res["id"], "sarif-123")
        self.assertEqual(res["processing_status"], "complete")
        self.assertEqual(len(captured_requests), 3)

        post_req = captured_requests[0]
        self.assertEqual(post_req.get_method(), "POST")  # type: ignore[attr-defined]
        self.assertEqual(
            post_req.get_header("Authorization"),  # type: ignore[attr-defined]
            "Bearer github_pat_test",
        )
        self.assertEqual(
            post_req.get_header("X-github-api-version"),  # type: ignore[attr-defined]
            cve.GITHUB_API_VERSION,
        )
        body = json.loads(post_req.data.decode("utf-8"))  # type: ignore[attr-defined]
        self.assertEqual(body["commit_sha"], "b" * 40)
        self.assertEqual(body["ref"], "refs/heads/main")
        self.assertTrue(body["validate"])
        round_tripped = json.loads(
            gzip.decompress(base64.b64decode(body["sarif"])).decode("utf-8")
        )
        self.assertEqual(round_tripped, sarif)

    def test_upload_retries_transient_503(self) -> None:
        calls = 0
        url = "https://api.github.com/repos/vorburger/nixfiles/code-scanning/sarifs"

        def fake_urlopen(req: object, timeout: int = 60) -> _FakeHttpResponse:
            nonlocal calls
            calls += 1
            if calls == 1:
                raise _make_http_error(url, 503, {"message": "Service Unavailable"})
            return _FakeHttpResponse(
                202, {"id": "sarif-retry", "url": f"{url}/sarif-retry"}
            )

        with mock.patch("urllib.request.urlopen", side_effect=fake_urlopen):
            res = cve.upload_sarif_batch(
                api_base="https://api.github.com",
                github_repo="vorburger/nixfiles",
                commit_sha="c" * 40,
                ref="refs/heads/main",
                started_at="2026-12-20T01:00:00Z",
                gz_payload=cve.encode_sarif_gzip({"version": "2.1.0", "runs": []}),
                token="github_pat_test",
                wait=False,
                sleep_fn=lambda _: None,
            )
        self.assertEqual(calls, 2)
        self.assertEqual(res["id"], "sarif-retry")

    def test_upload_error_diagnostics(self) -> None:
        url = "https://api.github.com/repos/vorburger/nixfiles/code-scanning/sarifs"
        for code, needle in (
            (401, "401 Unauthorized"),
            (403, "security_events: write"),
        ):
            with (
                self.subTest(code=code),
                mock.patch(
                    "urllib.request.urlopen",
                    side_effect=_make_http_error(url, code, {"message": "nope"}),
                ),
                self.assertRaises(cve.CveError) as ctx,
            ):
                cve.upload_sarif_batch(
                    api_base="https://api.github.com",
                    github_repo="vorburger/nixfiles",
                    commit_sha="d" * 40,
                    ref="refs/heads/main",
                    started_at="2026-12-20T01:00:00Z",
                    gz_payload=cve.encode_sarif_gzip({"version": "2.1.0", "runs": []}),
                    token="github_pat_test",
                    wait=False,
                    sleep_fn=lambda _: None,
                )
            self.assertIn(needle, str(ctx.exception))

        responses = [
            _FakeHttpResponse(202, {"id": "sarif-bad", "url": f"{url}/sarif-bad"}),
            _FakeHttpResponse(
                200,
                {"processing_status": "failed", "errors": ["invalid SARIF schema"]},
            ),
        ]
        with (
            mock.patch(
                "urllib.request.urlopen", side_effect=lambda *a, **kw: responses.pop(0)
            ),
            self.assertRaises(cve.CveError) as ctx,
        ):
            cve.upload_sarif_batch(
                api_base="https://api.github.com",
                github_repo="vorburger/nixfiles",
                commit_sha="d" * 40,
                ref="refs/heads/main",
                started_at="2026-12-20T01:00:00Z",
                gz_payload=cve.encode_sarif_gzip({"version": "2.1.0", "runs": []}),
                token="github_pat_test",
                wait=True,
                wait_timeout=30,
                sleep_fn=lambda _: None,
            )
        self.assertIn("invalid SARIF schema", str(ctx.exception))


if __name__ == "__main__":
    unittest.main()
