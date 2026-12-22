"""Multi-flake, channel-aware CVE scanner and reporter wrapping tiiuae/flakevuln."""

import argparse
import base64
import copy
import csv
import fcntl
import fnmatch
import gzip
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from collections.abc import Callable, Mapping, Sequence
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import yaml

UNIFIED_SCHEMA_VERSION = 1
SARIF_SCHEMA_URL = (
    "https://raw.githubusercontent.com/oasis-tcs/sarif-spec/main/"
    "sarif-2.1/schema/sarif-schema-2.1.0.json"
)
UNSTABLE_REF = "github:NixOS/nixpkgs/nixos-unstable"
DEFAULT_SYSTEM = "x86_64-linux"
DEFAULT_TRIAGE_REL = Path("security/cve-triage.yaml")
DEFAULT_OUT_REL = Path("output/cve-report")
DEFAULT_NIXPRS_EXCLUDE_PACKAGES = ("linux",)
GITHUB_API_BASE = "https://api.github.com"
GITHUB_API_VERSION = "2022-11-28"
GITHUB_SARIF_MAX_GZIP_BYTES = 9_500_000
GITHUB_SARIF_MAX_RUNS = 20
GITHUB_SARIF_SOFT_MAX_RESULTS = 5_000
GITHUB_SARIF_HARD_MAX_RESULTS = 25_000
DEFAULT_UPLOAD_WAIT_TIMEOUT = 180
ACTIONABILITY_LABELS = {
    "fixable_by_lock_update": "fixable by nix flake update",
    "fixed_in_unstable": "fixed in nixos-unstable",
    "unfixed_upstream": "unfixed upstream",
}
_SARIF_LEVEL_SEVERITY = {
    "error": "high",
    "warning": "medium",
    "note": "low",
}
_COMMIT_SHA_RE = re.compile(r"^[0-9a-fA-F]{40}$")
_GITHUB_SEGMENT_RE = re.compile(r"^[A-Za-z0-9._-]+$")
_TRANSIENT_HTTP_CODES = frozenset({429, 500, 502, 503, 504})

TRIAGE_CSV_COLUMNS = (
    "vuln_id",
    "whitelist",
    "package",
    "version_local",
    "version_local_regex",
    "version_nixpkgs",
    "version_upstream",
    "comment",
    "review_comment",
)
TRIAGE_ALLOWED_FIELDS = frozenset(TRIAGE_CSV_COLUMNS)

SEVERITY_ORDER = ("critical", "high", "medium", "low", "unknown")
SEVERITY_RANK = {
    "critical": 4,
    "high": 3,
    "medium": 2,
    "low": 1,
    "unknown": 0,
}

PIN_CURRENT = "current"
PIN_LOCK_UPDATED = "lock_updated"
PIN_NIX_UNSTABLE = "nix_unstable"

GH_TOKEN_HELP = """\
Error: --nixprs was requested, but neither GH_TOKEN nor GITHUB_TOKEN is set.

Configure a GitHub token before running with `--nixprs`:
  - Local shell (Fish — `-x` is required so child processes inherit it):
      set -x GH_TOKEN (gh auth token)
  - Local shell (Bash):
      export GH_TOKEN="$(gh auth token)"
  - On titan (ragenix secret):
      ragenix -e secrets/encrypted/cve-github-token.age
      (see docs/docs/reference/cve-report.md)
  - Or omit `--nixprs` (the default for interactive runs) to skip GitHub PR link enrichment.
"""

UPLOAD_TOKEN_HELP = """\
Error: GitHub Code Scanning upload requires GH_TOKEN or GITHUB_TOKEN.

Configure a fine-grained PAT with:
  - Repository access: Only select repositories -> vorburger/nixfiles
  - Repository permissions: Code scanning alerts: Read and write
    (GitHub automatically selects Metadata: Read-only)

Then pass it via:
  - Local shell (Fish — `-x` is required so child processes inherit it):
      set -x GH_TOKEN (gh auth token)
  - Local shell (Bash):
      export GH_TOKEN="$(gh auth token)"
  - On titan (ragenix secret):
      ragenix -e secrets/encrypted/cve-github-token.age
      (see docs/docs/reference/cve-report.md)
  - Or pass `--dry-run` to validate, filter, and batch without uploading.
"""


class CveError(RuntimeError):
    """Operational or configuration error (mapped to exit code 1)."""


@dataclass(frozen=True)
class TargetSpec:
    """One flake output attribute discovered for scanning."""

    group: str
    flakeref: str
    flake_dir: Path
    sarif_location: str
    input_name: str
    unstable_ref: str
    kind: str  # "host" | "package" | "devShell"
    short_name: str
    target_attr: str


@dataclass(frozen=True)
class ScanRunSpec:
    """One concrete flakevuln scan invocation."""

    run_id: str
    group: str
    flakeref: str
    input_name: str
    unstable_ref: str
    targets: tuple[TargetSpec, ...]
    sarif_location: str | None = None


@dataclass
class SummaryCounts:
    """Aggregated vulnerability counts."""

    critical: int = 0
    high: int = 0
    medium: int = 0
    low: int = 0
    unknown: int = 0
    active_total: int = 0
    fixable_by_lock_update: int = 0
    fixed_in_unstable: int = 0
    unfixed_upstream: int = 0
    actionability_unknown: int = 0
    whitelisted: int = 0
    patched: int = 0
    errors: int = 0

    def add_severity(self, sev: str) -> None:
        key = sev if sev in SEVERITY_RANK else "unknown"
        setattr(self, key, getattr(self, key) + 1)

    def to_dict(self) -> dict[str, int]:
        return {
            "critical": self.critical,
            "high": self.high,
            "medium": self.medium,
            "low": self.low,
            "unknown": self.unknown,
            "active_total": self.active_total,
            "fixable_by_lock_update": self.fixable_by_lock_update,
            "fixed_in_unstable": self.fixed_in_unstable,
            "unfixed_upstream": self.unfixed_upstream,
            "actionability_unknown": self.actionability_unknown,
            "whitelisted": self.whitelisted,
            "patched": self.patched,
            "errors": self.errors,
        }


@dataclass
class TriageData:
    """Validated YAML triage data."""

    source_path: Path
    entries: list[dict[str, str]] = field(default_factory=list)


def _utc_now_iso() -> str:
    return datetime.now(UTC).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def _safe_id(text: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "-", text).strip("-") or "target"


def _strip_token_env(env: Mapping[str, str]) -> dict[str, str]:
    clean = dict(env)
    clean.pop("GH_TOKEN", None)
    clean.pop("GITHUB_TOKEN", None)
    return clean


def resolve_github_token(env: Mapping[str, str]) -> str:
    """Return non-empty GH_TOKEN or GITHUB_TOKEN from env, else empty string."""
    return (env.get("GH_TOKEN") or env.get("GITHUB_TOKEN") or "").strip()


def normalize_severity(value: Any) -> str:
    """Normalize string or numeric CVSS severity to a canonical bucket."""
    if value is None:
        return "unknown"
    text = str(value).strip().lower()
    if not text or text == "nan":
        return "unknown"
    if text in {"critical", "high", "medium", "low"}:
        return text
    if text == "moderate":
        return "medium"
    if text in {"none", "info", "informational", "negligible"}:
        return "low"
    try:
        score = float(text)
    except ValueError:
        return "unknown"
    if score >= 9.0:
        return "critical"
    if score >= 7.0:
        return "high"
    if score >= 4.0:
        return "medium"
    if score > 0.0:
        return "low"
    return "unknown"


def _is_whitelisted_flag(value: Any) -> bool:
    if isinstance(value, bool):
        return value
    text = str(value).strip().lower()
    return text in {"true", "1", "yes"}


def _cell_str(value: Any) -> str:
    if value is None:
        return ""
    text = str(value).strip()
    return "" if text.lower() == "nan" else text


def load_triage_yaml(path: Path) -> TriageData:
    """Load and strictly validate security/cve-triage.yaml."""
    if not path.exists():
        raise CveError(f"Triage file not found: {path}")
    try:
        raw = yaml.safe_load(path.read_text(encoding="utf-8"))
    except (OSError, yaml.YAMLError) as err:
        raise CveError(f"Failed to parse triage YAML {path}: {err}") from err
    if raw is None:
        return TriageData(source_path=path, entries=[])
    if not isinstance(raw, dict):
        raise CveError(f"Triage YAML {path} must be a mapping with an `entries` list.")
    extra_top = set(raw.keys()) - {"entries"}
    if extra_top:
        raise CveError(
            f"Triage YAML {path} contains unknown top-level key(s): "
            f"{', '.join(sorted(extra_top))}"
        )
    raw_entries = raw.get("entries", [])
    if not isinstance(raw_entries, list):
        raise CveError(f"Triage YAML {path}: `entries` must be a list.")

    entries: list[dict[str, str]] = []
    for idx, item in enumerate(raw_entries):
        if not isinstance(item, dict):
            raise CveError(f"Triage YAML {path}: entries[{idx}] must be a mapping.")
        unknown = set(item.keys()) - TRIAGE_ALLOWED_FIELDS
        if unknown:
            raise CveError(
                f"Triage YAML {path}: entries[{idx}] has unknown field(s): "
                f"{', '.join(sorted(unknown))}"
            )
        vuln_id = _cell_str(item.get("vuln_id"))
        if not vuln_id:
            raise CveError(
                f"Triage YAML {path}: entries[{idx}] is missing non-empty `vuln_id`."
            )
        if "whitelist" not in item or not isinstance(item["whitelist"], bool):
            raise CveError(
                f"Triage YAML {path}: entries[{idx}] (`{vuln_id}`) must specify "
                "boolean `whitelist: true` or `whitelist: false`."
            )
        row: dict[str, str] = {}
        for col in TRIAGE_CSV_COLUMNS:
            if col == "whitelist":
                row[col] = "True" if item["whitelist"] else "False"
            elif col == "vuln_id":
                row[col] = vuln_id
            else:
                val = item.get(col)
                row[col] = "" if val is None else str(val)
        entries.append(row)
    return TriageData(source_path=path, entries=entries)


def write_triage_csv(data: TriageData, dest: Path) -> Path:
    """Write validated triage entries as flakevuln-compatible CSV."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    with dest.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(TRIAGE_CSV_COLUMNS))
        writer.writeheader()
        for entry in data.entries:
            writer.writerow(entry)
    return dest


def detect_repo_root(explicit: Path | None) -> Path:
    """Return explicit repo path, git top-level, or cwd."""
    if explicit is not None:
        return explicit.resolve()
    try:
        proc = subprocess.run(
            ["git", "rev-parse", "--show-toplevel"],
            check=True,
            capture_output=True,
            text=True,
        )
        top = proc.stdout.strip()
        if top:
            return Path(top).resolve()
    except (OSError, subprocess.CalledProcessError):
        pass
    return Path.cwd().resolve()


def get_git_info(repo: Path) -> tuple[str, bool]:
    """Return (HEAD sha or '', is_dirty)."""
    try:
        rev_proc = subprocess.run(
            ["git", "-C", str(repo), "rev-parse", "HEAD"],
            check=True,
            capture_output=True,
            text=True,
        )
        status_proc = subprocess.run(
            ["git", "-C", str(repo), "status", "--porcelain"],
            check=True,
            capture_output=True,
            text=True,
        )
        return rev_proc.stdout.strip(), bool(status_proc.stdout.strip())
    except (OSError, subprocess.CalledProcessError):
        return "", False


def discover_subflake_dirs(repo: Path) -> list[Path]:
    """Return sorted sub-flake directories matching flakes/*/flake.nix."""
    flakes_root = repo / "flakes"
    if not flakes_root.is_dir():
        return []
    dirs: list[Path] = []
    for entry in sorted(flakes_root.iterdir()):
        if entry.is_dir() and (entry / "flake.nix").is_file():
            dirs.append(entry.resolve())
    return dirs


def eval_flake_outputs(flake_dir: Path, system: str) -> dict[str, Any]:
    """Inspect a flake's inputs, nixosConfigurations, packages, and devShells."""
    expr = (
        f'let f = builtins.getFlake "path:{flake_dir}"; '
        f'sys = "{system}"; '
        "in { "
        "inputs = builtins.mapAttrs (_: i: toString i.outPath) (f.inputs or {}); "
        "nixosConfigurations = builtins.mapAttrs (_: c: toString c.pkgs.path) "
        "(f.nixosConfigurations or {}); "
        "packages = builtins.attrNames ((f.packages or {}).${sys} or {}); "
        "devShells = builtins.attrNames ((f.devShells or {}).${sys} or {}); "
        "}"
    )
    proc = subprocess.run(
        ["nix", "eval", "--json", "--impure", "--expr", expr],
        check=False,
        capture_output=True,
        text=True,
        env=_strip_token_env(os.environ),
    )
    if proc.returncode != 0:
        raise CveError(
            f"Failed to discover outputs for {flake_dir}:\n"
            f"{proc.stderr.strip() or proc.stdout.strip()}"
        )
    try:
        data = json.loads(proc.stdout)
    except json.JSONDecodeError as err:
        raise CveError(f"Invalid JSON from nix eval for {flake_dir}: {err}") from err
    if not isinstance(data, dict):
        raise CveError(f"Unexpected nix eval payload for {flake_dir}")
    return data


def classify_nixpkgs_input(
    pkgs_path: str, inputs_map: Mapping[str, str]
) -> tuple[str, str]:
    """Match a host's pkgs.path against flake inputs to determine channel name."""
    for name, out_path in inputs_map.items():
        if out_path == pkgs_path:
            unstable = UNSTABLE_REF if name != "nixpkgs" else ""
            return name, unstable
    if "nixpkgs" in inputs_map:
        return "nixpkgs", ""
    return "nixpkgs", ""


def _read_lock_nixpkgs_branch(flake_dir: Path, input_name: str) -> str:
    """Best-effort check of flake.lock original.ref for an input."""
    lock_path = flake_dir / "flake.lock"
    if not lock_path.is_file():
        return ""
    try:
        data = json.loads(lock_path.read_text(encoding="utf-8"))
        nodes = data.get("nodes", {})
        root_inputs = nodes.get(data.get("root", "root"), {}).get("inputs", {})
        node_key = root_inputs.get(input_name)
        if isinstance(node_key, str):
            original = nodes.get(node_key, {}).get("original", {})
            return str(original.get("ref", ""))
    except (OSError, json.JSONDecodeError):
        return ""
    return ""


def build_targets_from_eval(
    *,
    repo: Path,
    flake_dir: Path,
    label_prefix: str,
    eval_data: Mapping[str, Any],
    system: str,
) -> list[TargetSpec]:
    """Convert raw nix eval discovery output into TargetSpec records."""
    rel_dir = flake_dir.relative_to(repo).as_posix() if flake_dir != repo else "."
    sarif_location = "flake.nix" if rel_dir == "." else f"{rel_dir}/flake.nix"
    flakeref = str(flake_dir)
    inputs_map = eval_data.get("inputs") or {}
    if not isinstance(inputs_map, dict):
        inputs_map = {}

    targets: list[TargetSpec] = []

    hosts = eval_data.get("nixosConfigurations") or {}
    for host in sorted(hosts.keys()):
        pkgs_path = str(hosts[host])
        input_name, unstable_ref = classify_nixpkgs_input(pkgs_path, inputs_map)
        if not unstable_ref and input_name == "nixpkgs":
            ref = _read_lock_nixpkgs_branch(flake_dir, input_name)
            if ref and ref != "nixos-unstable" and "unstable" not in ref:
                unstable_ref = UNSTABLE_REF
        group = (
            f"{label_prefix}-{input_name}" if label_prefix == "root" else label_prefix
        )
        targets.append(
            TargetSpec(
                group=group,
                flakeref=flakeref,
                flake_dir=flake_dir,
                sarif_location=sarif_location,
                input_name=input_name,
                unstable_ref=unstable_ref,
                kind="host",
                short_name=host,
                target_attr=(
                    f"nixosConfigurations.{host}.config.system.build.toplevel"
                ),
            )
        )

    default_input = "nixpkgs"
    default_unstable = ""
    if default_input in inputs_map:
        ref = _read_lock_nixpkgs_branch(flake_dir, default_input)
        if ref and ref != "nixos-unstable" and "unstable" not in ref:
            default_unstable = UNSTABLE_REF
    default_group = (
        f"{label_prefix}-nixpkgs" if label_prefix == "root" else label_prefix
    )

    for pkg in sorted(eval_data.get("packages") or []):
        targets.append(
            TargetSpec(
                group=default_group,
                flakeref=flakeref,
                flake_dir=flake_dir,
                sarif_location=sarif_location,
                input_name=default_input,
                unstable_ref=default_unstable,
                kind="package",
                short_name=pkg,
                target_attr=f"packages.{system}.{pkg}",
            )
        )

    for shell in sorted(eval_data.get("devShells") or []):
        targets.append(
            TargetSpec(
                group=default_group,
                flakeref=flakeref,
                flake_dir=flake_dir,
                sarif_location=sarif_location,
                input_name=default_input,
                unstable_ref=default_unstable,
                kind="devShell",
                short_name=shell,
                target_attr=f"devShells.{system}.{shell}",
            )
        )

    return targets


def _target_match_tokens(target: TargetSpec, repo: Path) -> tuple[str, ...]:
    rel_dir = (
        target.flake_dir.relative_to(repo).as_posix()
        if target.flake_dir != repo
        else "root"
    )
    return (
        target.group,
        rel_dir,
        target.short_name,
        target.target_attr,
        f"{rel_dir}:{target.short_name}",
        f"{target.kind}:{target.short_name}",
        f"{rel_dir}#{target.target_attr}",
    )


def _matches_any(target: TargetSpec, repo: Path, patterns: Sequence[str]) -> bool:
    tokens = _target_match_tokens(target, repo)
    for pattern in patterns:
        for token in tokens:
            if fnmatch.fnmatchcase(token, pattern):
                return True
    return False


def filter_targets(
    targets: Sequence[TargetSpec],
    repo: Path,
    only: Sequence[str],
    exclude: Sequence[str],
) -> list[TargetSpec]:
    """Apply --only and --exclude glob filters."""
    result: list[TargetSpec] = []
    for target in targets:
        if only and not _matches_any(target, repo, only):
            continue
        if exclude and _matches_any(target, repo, exclude):
            continue
        result.append(target)
    return result


def member_label_for_target(target: TargetSpec, repo: Path) -> str:
    """Return a concise attribution label for a discovered target."""
    if target.flake_dir != repo:
        rel = target.flake_dir.relative_to(repo).as_posix()
        return f"{rel}:{target.short_name}"
    if target.kind == "host":
        return target.short_name
    if target.kind == "package":
        return f"pkg:{target.short_name}"
    if target.kind == "devShell":
        return f"devShell:{target.short_name}"
    return target.short_name


def eval_union_closures(repo: Path, system: str) -> list[str]:
    """Return available channel names under legacyPackages.<system>.cve-closures."""
    expr = (
        f'let f = builtins.getFlake "path:{repo}"; '
        f'closures = ((f.legacyPackages or {{}})."{system}" or {{}})."cve-closures" or {{}}; '
        "in builtins.attrNames closures"
    )
    proc = subprocess.run(
        ["nix", "eval", "--json", "--impure", "--expr", expr],
        check=False,
        capture_output=True,
        text=True,
        env=_strip_token_env(os.environ),
    )
    if proc.returncode != 0:
        return []
    try:
        data = json.loads(proc.stdout)
    except json.JSONDecodeError:
        return []
    if not isinstance(data, list):
        return []
    return sorted(str(item) for item in data)


def plan_union_targets(
    repo: Path,
    system: str,
    union_channels: Sequence[str],
    discovered_targets: Sequence[TargetSpec],
) -> tuple[list[TargetSpec], dict[str, list[TargetSpec]]]:
    """Build union TargetSpecs per channel and map each to its member targets.

    Any sub-flake not sharing the root nixpkgs revision (or using unsupported extra
    inputs) is returned as a standalone TargetSpec so nothing is silently skipped.
    """
    channel_set = set(union_channels)
    members_by_channel: dict[str, list[TargetSpec]] = {
        ch: [] for ch in sorted(channel_set)
    }
    standalone: list[TargetSpec] = []

    root_nixpkgs_rev = ""
    lock_path = repo / "flake.lock"
    if lock_path.is_file():
        try:
            lock_data = json.loads(lock_path.read_text(encoding="utf-8"))
            root_nixpkgs_rev = str(
                lock_data.get("nodes", {})
                .get("nixpkgs", {})
                .get("locked", {})
                .get("rev", "")
            )
        except (OSError, json.JSONDecodeError):
            root_nixpkgs_rev = ""

    for t in discovered_targets:
        if t.flake_dir == repo:
            ch = t.input_name if t.input_name in channel_set else "nixpkgs"
            if ch in members_by_channel:
                members_by_channel[ch].append(t)
            else:
                standalone.append(t)
            continue

        # Only fold sub-flakes into the root nixpkgs union when they share the
        # exact same locked nixpkgs revision and declare only `nixpkgs`.
        in_union = False
        if "nixpkgs" in channel_set and root_nixpkgs_rev:
            sub_lock = t.flake_dir / "flake.lock"
            if sub_lock.is_file():
                try:
                    sd = json.loads(sub_lock.read_text(encoding="utf-8"))
                    root_inputs = (
                        sd.get("nodes", {})
                        .get(sd.get("root", "root"), {})
                        .get("inputs", {})
                    )
                    sub_rev = str(
                        sd.get("nodes", {})
                        .get("nixpkgs", {})
                        .get("locked", {})
                        .get("rev", "")
                    )
                    if (
                        list(root_inputs.keys()) == ["nixpkgs"]
                        and sub_rev == root_nixpkgs_rev
                    ):
                        in_union = True
                except (OSError, json.JSONDecodeError):
                    in_union = False
        if in_union:
            members_by_channel["nixpkgs"].append(t)
        else:
            standalone.append(t)

    union_specs: list[TargetSpec] = []
    members_by_attr: dict[str, list[TargetSpec]] = {}
    for ch in sorted(channel_set):
        members = members_by_channel.get(ch, [])
        if not members:
            continue
        target_attr = f"legacyPackages.{system}.cve-closures.{ch}"
        unstable_ref = UNSTABLE_REF if ch != "nixpkgs" else ""
        short_name = (
            f"{ch} (all unstable + flakes/*)"
            if ch == "nixpkgs"
            else f"{ch} (all stable)"
        )
        union_specs.append(
            TargetSpec(
                group=f"union-{ch}",
                flakeref=str(repo),
                flake_dir=repo,
                sarif_location="flake.nix",
                input_name=ch,
                unstable_ref=unstable_ref,
                kind="union",
                short_name=short_name,
                target_attr=target_attr,
            )
        )
        members_by_attr[target_attr] = members

    return union_specs + standalone, members_by_attr


def _normalize_member_drvs(data: Any) -> list[tuple[str, str]]:
    """Normalize cve-closure-members or fallback eval output into (label, drvPath) pairs."""
    pairs: list[tuple[str, str]] = []
    if isinstance(data, dict):
        for k, v in data.items():
            label = str(k)
            if isinstance(v, str) and v:
                pairs.append((label, v))
            elif isinstance(v, list):
                for item in v:
                    if isinstance(item, str) and item:
                        pairs.append((label, item))
    elif isinstance(data, list):
        for item in data:
            if not isinstance(item, dict):
                continue
            label = str(item.get("label") or item.get("name") or "")
            drv = str(item.get("drv") or item.get("drvPath") or "")
            if label and drv:
                pairs.append((label, drv))
    return pairs


def _resolve_member_drvs(
    repo: Path,
    system: str,
    members: Sequence[TargetSpec],
    *,
    channel: str | None = None,
) -> list[tuple[str, str]]:
    """Batch-resolve (label, .drvPath) pairs for union member targets via nix eval."""
    if not members:
        return []
    if channel:
        fast_expr = (
            f'let root = builtins.getFlake "path:{repo}"; '
            f'members = ((root.legacyPackages or {{}})."{system}" or {{}})."cve-closure-members" or {{}}; '
            f'in members."{channel}" or []'
        )
        fast_proc = subprocess.run(
            ["nix", "eval", "--json", "--impure", "--expr", fast_expr],
            check=False,
            capture_output=True,
            text=True,
            env=_strip_token_env(os.environ),
        )
        if fast_proc.returncode == 0:
            try:
                fast_data = json.loads(fast_proc.stdout)
            except json.JSONDecodeError:
                fast_data = None
            fast_pairs = _normalize_member_drvs(fast_data)
            if fast_pairs:
                return fast_pairs

    lines: list[str] = []
    for m in members:
        label = member_label_for_target(m, repo)
        if m.flake_dir == repo:
            if m.kind == "host":
                expr = f'root.nixosConfigurations."{m.short_name}".config.system.build.toplevel.drvPath'
            elif m.kind == "package":
                expr = f'root.packages."{system}"."{m.short_name}".drvPath'
            elif m.kind == "devShell":
                expr = f'root.devShells."{system}"."{m.short_name}".drvPath'
            else:
                continue
        else:
            sub = (
                f'(let sf = import (/. + "{m.flake_dir}/flake.nix"); '
                f"in sf.outputs {{ self = sf; inherit (root.inputs) nixpkgs; }})"
            )
            if m.kind == "host":
                expr = f'{sub}.nixosConfigurations."{m.short_name}".config.system.build.toplevel.drvPath'
            elif m.kind == "package":
                expr = f'{sub}.packages."{system}"."{m.short_name}".drvPath'
            elif m.kind == "devShell":
                expr = f'{sub}.devShells."{system}"."{m.short_name}".drvPath'
            else:
                continue
        lines.append(f'  {{ label = "{label}"; drv = {expr}; }}')

    nix_expr = (
        f'let root = builtins.getFlake "path:{repo}"; in [\n' + "\n".join(lines) + "\n]"
    )
    proc = subprocess.run(
        ["nix", "eval", "--json", "--impure", "--expr", nix_expr],
        check=False,
        capture_output=True,
        text=True,
        env=_strip_token_env(os.environ),
    )
    if proc.returncode != 0:
        err_snippet = (proc.stderr or proc.stdout or "").strip().splitlines()
        summary = " | ".join(err_snippet[:5]) if err_snippet else "unknown error"
        print(
            f"Warning: failed to resolve member derivations for attribution: {summary}",
            file=sys.stderr,
        )
        return []
    try:
        data = json.loads(proc.stdout)
    except json.JSONDecodeError:
        return []
    return _normalize_member_drvs(data)


def build_drv_to_members(
    member_drvs: Mapping[str, str] | Sequence[tuple[str, str]],
) -> dict[str, set[str]]:
    """Map every requisite .drv path to the member labels whose closure contains it."""
    items = (
        list(member_drvs.items())
        if isinstance(member_drvs, Mapping)
        else list(member_drvs)
    )
    drv_to_members: dict[str, set[str]] = {}
    for label, drv_path in items:
        if not drv_path.endswith(".drv") or not Path(drv_path).exists():
            continue
        proc = subprocess.run(
            ["nix-store", "--query", "--requisites", drv_path],
            check=False,
            capture_output=True,
            text=True,
            env=_strip_token_env(os.environ),
        )
        if proc.returncode != 0:
            continue
        for line in proc.stdout.splitlines():
            req = line.strip()
            if req.endswith(".drv"):
                drv_to_members.setdefault(req, set()).add(label)
    return drv_to_members


def attribute_findings_to_members(
    raw: Mapping[str, Any],
    drv_to_members: Mapping[str, set[str]],
) -> dict[tuple[str, str], list[str]]:
    """Map (target, finding_id) pairs from component_evidence to affected member labels."""
    finding_members: dict[tuple[str, str], set[str]] = {}
    for comp in raw.get("component_evidence") or []:
        if not isinstance(comp, dict):
            continue
        if str(comp.get("pintype", "")) != PIN_CURRENT:
            continue
        target = str(comp.get("target", ""))
        finding_id = _cell_str(comp.get("finding_id"))
        drv_path = _cell_str(comp.get("drv_path"))
        if not target or not finding_id or not drv_path:
            continue
        members = drv_to_members.get(drv_path)
        if members:
            finding_members.setdefault((target, finding_id), set()).update(members)
    return {key: sorted(vals) for key, vals in finding_members.items()}


def discover_all_targets(
    repo: Path,
    system: str,
    only: Sequence[str] = (),
    exclude: Sequence[str] = (),
) -> list[TargetSpec]:
    """Discover all targets in the root flake and flakes/*/ sub-flakes."""
    targets: list[TargetSpec] = []
    if (repo / "flake.nix").is_file():
        root_eval = eval_flake_outputs(repo, system)
        targets.extend(
            build_targets_from_eval(
                repo=repo,
                flake_dir=repo,
                label_prefix="root",
                eval_data=root_eval,
                system=system,
            )
        )
    for subflake_dir in discover_subflake_dirs(repo):
        label = f"flakes-{subflake_dir.name}"
        sub_eval = eval_flake_outputs(subflake_dir, system)
        targets.extend(
            build_targets_from_eval(
                repo=repo,
                flake_dir=subflake_dir,
                label_prefix=label,
                eval_data=sub_eval,
                system=system,
            )
        )
    return filter_targets(targets, repo, only, exclude)


def plan_scan_runs(
    targets: Sequence[TargetSpec], *, sarif: bool, relock: bool
) -> list[ScanRunSpec]:
    """Group targets into flakevuln scan invocations."""
    if sarif:
        runs: list[ScanRunSpec] = []
        used: set[str] = set()
        for t in targets:
            base = _safe_id(f"{t.group}__{t.kind}-{t.short_name}")
            run_id = base
            idx = 2
            while run_id in used:
                run_id = f"{base}-{idx}"
                idx += 1
            used.add(run_id)
            runs.append(
                ScanRunSpec(
                    run_id=run_id,
                    group=t.group,
                    flakeref=t.flakeref,
                    input_name=t.input_name,
                    unstable_ref=t.unstable_ref if relock else "",
                    targets=(t,),
                    sarif_location=t.sarif_location,
                )
            )
        return runs

    grouped: dict[tuple[str, str, str, str], list[TargetSpec]] = {}
    for t in targets:
        unstable = t.unstable_ref if relock else ""
        key = (t.group, t.flakeref, t.input_name, unstable)
        grouped.setdefault(key, []).append(t)

    runs = []
    for (group, flakeref, input_name, unstable), group_targets in grouped.items():
        runs.append(
            ScanRunSpec(
                run_id=_safe_id(group),
                group=group,
                flakeref=flakeref,
                input_name=input_name,
                unstable_ref=unstable,
                targets=tuple(group_targets),
                sarif_location=None,
            )
        )
    return runs


@contextmanager
def scanner_cache_lock(env: Mapping[str, str]):
    """Serialize scanner invocations across parallel worktrees via flock."""
    cache_home = Path(env.get("XDG_CACHE_HOME") or (Path.home() / ".cache"))
    lock_dir = cache_home / "nixfiles-cve"
    lock_dir.mkdir(parents=True, exist_ok=True)
    lock_path = lock_dir / "scanner.lock"
    with lock_path.open("a+", encoding="utf-8") as handle:
        fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(handle.fileno(), fcntl.LOCK_UN)


def _comparison_enabled(raw: Mapping[str, Any], pintype: str) -> bool:
    state = raw.get("comparison_state") or {}
    if not isinstance(state, dict):
        return False
    entry = state.get(pintype)
    return isinstance(entry, dict) and entry.get("show") is True


def _comparison_unchanged(raw: Mapping[str, Any], pintype: str) -> bool:
    state = raw.get("comparison_state") or {}
    if not isinstance(state, dict):
        return False
    entry = state.get(pintype)
    if not isinstance(entry, dict) or entry.get("show") is not False:
        return False
    reason = str(entry.get("skip_reason") or "").lower()
    return "did not change" in reason


def _completed_pin_set(raw: Mapping[str, Any]) -> set[tuple[str, str]]:
    completed: set[tuple[str, str]] = set()
    for item in raw.get("completed_scans") or []:
        if isinstance(item, list) and len(item) == 3:
            completed.add((str(item[1]), str(item[2])))
    return completed


def _parse_error_entries(raw: Mapping[str, Any]) -> list[dict[str, str]]:
    errors: list[dict[str, str]] = []
    raw_errors = raw.get("errors") or {}
    if not isinstance(raw_errors, dict):
        return errors
    for key, msg in raw_errors.items():
        target = ""
        pintype = ""
        try:
            parsed = json.loads(key)
            if isinstance(parsed, list) and len(parsed) == 3:
                target = str(parsed[1])
                pintype = str(parsed[2])
        except json.JSONDecodeError:
            pass
        errors.append(
            {
                "key": str(key),
                "target": target,
                "pintype": pintype,
                "message": str(msg),
            }
        )
    return errors


def _format_url(value: Any) -> str:
    text = _cell_str(value)
    return text if text.startswith(("http://", "https://")) else ""


def aggregate_findings(
    *,
    repo: Path,
    git_rev: str,
    git_dirty: bool,
    relock_enabled: bool,
    triage_file: str | None,
    run_records: Sequence[dict[str, Any]],
    scan_strategy: str = "per-target",
) -> dict[str, Any]:
    """Aggregate per-run flakevuln schema-v2 JSON files into unified schema v1."""
    overall = SummaryCounts()
    groups_out: dict[str, dict[str, Any]] = {}
    findings_out: list[dict[str, Any]] = []
    affected_counts: dict[str, SummaryCounts] = {}

    for rec in run_records:
        run_id = rec["run_id"]
        group_name = rec["group"]
        raw = rec["raw"]
        raw_rel = rec["raw_rel"]
        sarif_rel = rec.get("sarif_rel")
        target_meta: dict[str, dict[str, str]] = rec.get("target_meta", {})
        drv_to_members: Mapping[str, set[str]] = rec.get("drv_to_members") or {}
        finding_member_map = (
            attribute_findings_to_members(raw, drv_to_members) if drv_to_members else {}
        )
        for member_label in rec.get("member_labels") or []:
            affected_counts.setdefault(member_label, SummaryCounts())

        group_entry = groups_out.setdefault(
            group_name,
            {
                "flakeref": str(raw.get("flakeref", rec.get("flakeref", ""))),
                "input_name": str(raw.get("input_name", rec.get("input_name", ""))),
                "unstable_ref": str(
                    raw.get("unstable_ref", rec.get("unstable_ref", ""))
                ),
                "runs": [],
                "targets": {},
                "summary": SummaryCounts().to_dict(),
                "errors": [],
            },
        )
        group_entry["runs"].append(
            {
                "run_id": run_id,
                "raw_file": raw_rel,
                "sarif_file": sarif_rel,
                "detail_readme": f"details/{run_id}/README.md",
                "targets": list(target_meta.keys()),
            }
        )

        group_summary = SummaryCounts(**group_entry["summary"])
        errors = _parse_error_entries(raw)
        if errors:
            group_entry["errors"].extend(errors)
            group_summary.errors += len(errors)
            overall.errors += len(errors)

        error_pins = {(e["target"], e["pintype"]) for e in errors}
        completed = _completed_pin_set(raw)
        lock_enabled = _comparison_enabled(raw, PIN_LOCK_UPDATED)
        unstable_enabled = _comparison_enabled(raw, PIN_NIX_UNSTABLE)

        scan_rows = raw.get("scan_rows") or []
        keys_by_target_pin: dict[tuple[str, str], set[tuple[str, str]]] = {}
        current_rows_by_target: dict[str, list[dict[str, Any]]] = {}

        for row in scan_rows:
            if not isinstance(row, dict):
                continue
            target = str(row.get("target", ""))
            pintype = str(row.get("pintype", ""))
            vuln_id = _cell_str(row.get("vuln_id"))
            package = _cell_str(row.get("package"))
            if target and pintype and vuln_id and package:
                keys_by_target_pin.setdefault((target, pintype), set()).add(
                    (vuln_id, package)
                )
            if pintype == PIN_CURRENT:
                current_rows_by_target.setdefault(target, []).append(row)

        patched_by_target: dict[str, int] = {}
        for ef in raw.get("evidence_findings") or []:
            if (
                isinstance(ef, dict)
                and str(ef.get("pintype", "")) == PIN_CURRENT
                and ef.get("suppressed_by_patch_evidence") is True
            ):
                t = str(ef.get("target", ""))
                patched_by_target[t] = patched_by_target.get(t, 0) + 1

        all_targets = list(
            dict.fromkeys(
                list(target_meta.keys())
                + [
                    str(pair[1])
                    for pair in (raw.get("scanned_targets") or [])
                    if isinstance(pair, list) and len(pair) == 2
                ]
                + list(current_rows_by_target.keys())
            )
        )

        for target in all_targets:
            t_meta = target_meta.get(target, {})
            t_summary = SummaryCounts()
            t_errors = [e for e in errors if e["target"] == target]
            t_summary.errors = len(t_errors)
            t_patched = patched_by_target.get(target, 0)
            t_summary.patched = t_patched
            group_summary.patched += t_patched
            overall.patched += t_patched

            lock_ok = (
                lock_enabled
                and (target, PIN_LOCK_UPDATED) in completed
                and (target, PIN_LOCK_UPDATED) not in error_pins
            )
            lock_unchanged = _comparison_unchanged(raw, PIN_LOCK_UPDATED)
            unstable_ok = (
                unstable_enabled
                and (target, PIN_NIX_UNSTABLE) in completed
                and (target, PIN_NIX_UNSTABLE) not in error_pins
            )
            lock_keys = keys_by_target_pin.get((target, PIN_LOCK_UPDATED), set())
            unstable_keys = keys_by_target_pin.get((target, PIN_NIX_UNSTABLE), set())

            for row in current_rows_by_target.get(target, []):
                vuln_id = _cell_str(row.get("vuln_id"))
                package = _cell_str(row.get("package"))
                version = _cell_str(row.get("version_local"))
                severity = normalize_severity(row.get("severity"))
                whitelisted = _is_whitelisted_flag(row.get("whitelist", "False"))
                comment = _cell_str(row.get("whitelist_comment"))
                url = _format_url(row.get("url"))

                key = (vuln_id, package)
                if lock_ok and key not in lock_keys:
                    actionability = "fixable_by_lock_update"
                elif unstable_ok and key not in unstable_keys:
                    actionability = "fixed_in_unstable"
                elif lock_ok or unstable_ok or lock_unchanged:
                    actionability = "unfixed_upstream"
                else:
                    actionability = "unknown"

                if whitelisted:
                    t_summary.whitelisted += 1
                    group_summary.whitelisted += 1
                    overall.whitelisted += 1
                else:
                    t_summary.active_total += 1
                    t_summary.add_severity(severity)
                    group_summary.active_total += 1
                    group_summary.add_severity(severity)
                    overall.active_total += 1
                    overall.add_severity(severity)
                    if actionability == "fixable_by_lock_update":
                        t_summary.fixable_by_lock_update += 1
                        group_summary.fixable_by_lock_update += 1
                        overall.fixable_by_lock_update += 1
                    elif actionability == "fixed_in_unstable":
                        t_summary.fixed_in_unstable += 1
                        group_summary.fixed_in_unstable += 1
                        overall.fixed_in_unstable += 1
                    elif actionability == "unfixed_upstream":
                        t_summary.unfixed_upstream += 1
                        group_summary.unfixed_upstream += 1
                        overall.unfixed_upstream += 1
                    else:
                        t_summary.actionability_unknown += 1
                        group_summary.actionability_unknown += 1
                        overall.actionability_unknown += 1

                finding_id = _cell_str(row.get("finding_id"))
                default_label = t_meta.get("label") or t_meta.get("short_name", target)
                if t_meta.get("kind") == "union":
                    affected_targets = finding_member_map.get((target, finding_id), [])
                else:
                    affected_targets = [default_label] if default_label else []

                for m_label in affected_targets:
                    mc = affected_counts.setdefault(m_label, SummaryCounts())
                    if whitelisted:
                        mc.whitelisted += 1
                    else:
                        mc.active_total += 1
                        mc.add_severity(severity)
                        if actionability == "fixable_by_lock_update":
                            mc.fixable_by_lock_update += 1
                        elif actionability == "fixed_in_unstable":
                            mc.fixed_in_unstable += 1
                        elif actionability == "unfixed_upstream":
                            mc.unfixed_upstream += 1
                        else:
                            mc.actionability_unknown += 1

                findings_out.append(
                    {
                        "group": group_name,
                        "run_id": run_id,
                        "target": target,
                        "kind": t_meta.get("kind", ""),
                        "short_name": t_meta.get("short_name", target),
                        "affected_targets": affected_targets,
                        "vuln_id": vuln_id,
                        "severity": severity,
                        "severity_raw": _cell_str(row.get("severity")),
                        "package": package,
                        "version": version,
                        "actionability": actionability,
                        "whitelisted": whitelisted,
                        "comment": comment,
                        "url": url,
                        "flake_input": _cell_str(row.get("flake_input")),
                        "patch_state": _cell_str(row.get("patch_state")),
                        "detail_readme": f"details/{run_id}/README.md",
                    }
                )

            group_entry["targets"][target] = {
                "kind": t_meta.get("kind", ""),
                "short_name": t_meta.get("short_name", target),
                "run_id": run_id,
                "detail_readme": f"details/{run_id}/README.md",
                "summary": t_summary.to_dict(),
                "errors": t_errors,
            }

        group_entry["summary"] = group_summary.to_dict()

    findings_out.sort(
        key=lambda f: (
            -SEVERITY_RANK.get(f["severity"], 0),
            f["actionability"] != "fixable_by_lock_update",
            f["group"],
            f["short_name"],
            f["package"],
            f["vuln_id"],
        )
    )

    return {
        "schema_version": UNIFIED_SCHEMA_VERSION,
        "generated_at": _utc_now_iso(),
        "repo": str(repo),
        "git_rev": git_rev,
        "git_dirty": git_dirty,
        "scan_strategy": scan_strategy,
        "relock_enabled": relock_enabled,
        "triage_file": triage_file,
        "summary": overall.to_dict(),
        "affected_targets": {
            k: v.to_dict() for k, v in sorted(affected_counts.items())
        },
        "groups": groups_out,
        "findings": findings_out,
    }


def sarif_category_id(group: str, run_id: str, group_counts: Mapping[str, int]) -> str:
    """Return a GitHub Code Scanning automationDetails.id ending in '/'.

    GitHub treats everything before the final '/' as the category name, so the
    trailing slash ensures the full identifier maps cleanly to one category.
    """
    if group_counts.get(group, 1) > 1:
        return f"nixfiles-cve/{_safe_id(run_id)}/"
    clean_group = group.removeprefix("union-")
    return f"nixfiles-cve/{_safe_id(clean_group)}/"


def enrich_sarif_run(
    run: Mapping[str, Any],
    *,
    category_id: str,
    channel: str,
    group: str,
    findings_by_key: Mapping[tuple[str, str, str], Mapping[str, Any]],
) -> dict[str, Any]:
    """Attach category metadata, region.startLine, affected targets, and actionability."""
    enriched = copy.deepcopy(dict(run))
    enriched["automationDetails"] = {"id": category_id}

    for result in enriched.get("results") or []:
        if not isinstance(result, dict):
            continue
        for loc in result.get("locations") or []:
            if not isinstance(loc, dict):
                continue
            phys = loc.get("physicalLocation")
            if isinstance(phys, dict) and "region" not in phys:
                phys["region"] = {"startLine": 1}

        props = result.setdefault("properties", {})
        if not isinstance(props, dict):
            props = {}
            result["properties"] = props

        props["channel"] = channel
        props["group"] = group

        rule_id = _cell_str(result.get("ruleId"))
        package = _cell_str(props.get("package"))
        version = _cell_str(props.get("version"))
        finding = findings_by_key.get(
            (rule_id, package, version)
        ) or findings_by_key.get((rule_id, package, ""))

        if finding is None:
            continue

        affected = [str(x) for x in (finding.get("affected_targets") or []) if str(x)]
        actionability = _cell_str(finding.get("actionability"))
        if affected:
            props["affectedTargets"] = affected
        if actionability:
            props["actionability"] = actionability

        msg = result.setdefault("message", {})
        if not isinstance(msg, dict):
            msg = {"text": str(msg)}
            result["message"] = msg
        text = str(msg.get("text") or "").strip()
        additions: list[str] = []
        if affected and "Affected:" not in text:
            shown = ", ".join(affected[:10])
            extra = len(affected) - 10
            if extra > 0:
                shown = f"{shown} (+{extra} more)"
            additions.append(f"Affected: {shown}.")
        action_label = ACTIONABILITY_LABELS.get(actionability)
        if action_label and "Actionability:" not in text:
            additions.append(f"Actionability: {action_label}.")
        if additions:
            msg["text"] = f"{text} {' '.join(additions)}".strip()

    return enriched


def _build_findings_index_by_run(
    unified: Mapping[str, Any] | None,
) -> dict[str, dict[tuple[str, str, str], Mapping[str, Any]]]:
    index: dict[str, dict[tuple[str, str, str], Mapping[str, Any]]] = {}
    if not unified:
        return index
    for finding in unified.get("findings") or []:
        if not isinstance(finding, dict):
            continue
        run_id = _cell_str(finding.get("run_id"))
        vuln_id = _cell_str(finding.get("vuln_id"))
        package = _cell_str(finding.get("package"))
        version = _cell_str(finding.get("version"))
        if not run_id or not vuln_id:
            continue
        bucket = index.setdefault(run_id, {})
        bucket[(vuln_id, package, version)] = finding
        bucket.setdefault((vuln_id, package, ""), finding)
    return index


def merge_sarif_files(
    sarif_paths: Sequence[Path],
    out_path: Path,
    *,
    run_records: Sequence[Mapping[str, Any]] | None = None,
    unified: Mapping[str, Any] | None = None,
) -> Path:
    """Merge multiple SARIF 2.1.0 documents into a single file.

    When `run_records` is provided, each run is enriched with a distinct
    `automationDetails.id`, `region.startLine = 1`, affected targets, and
    actionability derived from `unified`.
    """
    merged_runs: list[Any] = []
    if run_records is not None:
        findings_by_run = _build_findings_index_by_run(unified)
        sarif_records: list[tuple[Mapping[str, Any], Path]] = []
        base_dir = out_path.parent
        for rec in run_records:
            sarif_rel = rec.get("sarif_rel")
            if not sarif_rel:
                continue
            path = base_dir / str(sarif_rel)
            if path.is_file():
                sarif_records.append((rec, path))
        group_counts: dict[str, int] = {}
        for rec, _ in sarif_records:
            group = str(rec.get("group") or "")
            group_counts[group] = group_counts.get(group, 0) + 1
        for rec, path in sarif_records:
            data = json.loads(path.read_text(encoding="utf-8"))
            runs = data.get("runs") or []
            if not isinstance(runs, list):
                continue
            run_id = str(rec.get("run_id") or "")
            group = str(rec.get("group") or "")
            channel = str(rec.get("input_name") or group)
            category_id = sarif_category_id(group, run_id, group_counts)
            run_findings = findings_by_run.get(run_id, {})
            for run_idx, run in enumerate(runs):
                if not isinstance(run, dict):
                    continue
                eff_category = (
                    category_id
                    if len(runs) == 1
                    else f"{category_id.rstrip('/')}-{run_idx + 1}/"
                )
                merged_runs.append(
                    enrich_sarif_run(
                        run,
                        category_id=eff_category,
                        channel=channel,
                        group=group,
                        findings_by_key=run_findings,
                    )
                )
    else:
        for path in sarif_paths:
            if not path.is_file():
                continue
            data = json.loads(path.read_text(encoding="utf-8"))
            runs = data.get("runs") or []
            if isinstance(runs, list):
                merged_runs.extend(runs)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "$schema": SARIF_SCHEMA_URL,
        "version": "2.1.0",
        "runs": merged_runs,
    }
    tmp = out_path.with_name(f".{out_path.name}.tmp")
    tmp.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    tmp.replace(out_path)
    return out_path


def _md_escape(text: str) -> str:
    return text.replace("|", "\\|").replace("\n", " ").strip()


def _format_affected(f: Mapping[str, Any]) -> str:
    affected = f.get("affected_targets") or []
    if not affected:
        return "-"
    shown = ", ".join(f"`{_md_escape(str(x))}`" for x in affected[:3])
    extra = len(affected) - 3
    if extra > 0:
        return f"{shown} (+{extra})"
    return shown


def _affected_sort_key(label: str) -> tuple[int, str]:
    if label.startswith("flakes/"):
        return (1, label)
    if label.startswith("devShell:"):
        return (2, label)
    if label.startswith("pkg:"):
        return (3, label)
    return (0, label)


def _format_finding_table(findings: Sequence[Mapping[str, Any]]) -> list[str]:
    if not findings:
        return ["_None._", ""]
    lines = [
        "| Severity | Vuln | Package | Version | Affected | Action | Details |",
        "| --- | --- | --- | --- | --- | --- | --- |",
    ]
    for f in findings:
        vuln = _md_escape(f["vuln_id"])
        if f.get("url"):
            vuln = f"[{vuln}]({f['url']})"
        detail = f"[report]({f['detail_readme']})"
        lines.append(
            "| "
            + " | ".join(
                [
                    _md_escape(f["severity"].upper()),
                    vuln,
                    f"`{_md_escape(f['package'])}`",
                    f"`{_md_escape(f['version'])}`" if f.get("version") else "-",
                    _format_affected(f),
                    _md_escape(f["actionability"].replace("_", " ")),
                    detail,
                ]
            )
            + " |"
        )
    lines.append("")
    return lines


def render_report_md(
    unified: Mapping[str, Any],
    *,
    min_severity: str = "unknown",
) -> str:
    """Render top-level Markdown report from unified findings.json."""
    min_rank = SEVERITY_RANK.get(min_severity, 0)
    summary = unified.get("summary") or {}
    git_rev = str(unified.get("git_rev") or "")[:12] or "(unknown)"
    dirty_tag = " (dirty)" if unified.get("git_dirty") else ""
    mode = (
        "re-lock diff" if unified.get("relock_enabled") else "pinned-only (--no-relock)"
    )
    strategy = (
        "union (per-channel)"
        if unified.get("scan_strategy") == "union"
        else "per-target"
    )
    triage = unified.get("triage_file") or "(none)"

    lines = [
        "# Nixfiles CVE Vulnerability Report",
        "",
        f"- **Generated:** `{unified.get('generated_at', '')}`",
        f"- **Git revision:** `{git_rev}{dirty_tag}`",
        f"- **Scan strategy:** {strategy}",
        f"- **Scan mode:** {mode}",
        f"- **Triage file:** `{triage}`",
        f"- **Minimum rendered severity:** `{min_severity}`",
        "",
        "## Executive Summary",
        "",
        "| Total Active | Critical | High | Medium | Low | Unknown | Fixable by Lock Update | Fixed in Unstable | Whitelisted | Patched | Errors |",
        "| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
        (
            f"| {summary.get('active_total', 0)} "
            f"| {summary.get('critical', 0)} "
            f"| {summary.get('high', 0)} "
            f"| {summary.get('medium', 0)} "
            f"| {summary.get('low', 0)} "
            f"| {summary.get('unknown', 0)} "
            f"| {summary.get('fixable_by_lock_update', 0)} "
            f"| {summary.get('fixed_in_unstable', 0)} "
            f"| {summary.get('whitelisted', 0)} "
            f"| {summary.get('patched', 0)} "
            f"| {summary.get('errors', 0)} |"
        ),
        "",
        "### By Group & Target",
        "",
        "| Group | Target | Kind | Critical | High | Medium | Low | Unknown | Fixable | Whitelisted | Patched | Errors | Details |",
        "| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |",
    ]

    all_errors: list[tuple[str, str, str]] = []
    groups = unified.get("groups") or {}
    for group_name, group_data in sorted(groups.items()):
        for err in group_data.get("errors") or []:
            all_errors.append(
                (group_name, str(err.get("target", "")), str(err.get("message", "")))
            )
        targets = group_data.get("targets") or {}
        for target_data in sorted(
            targets.values(), key=lambda t: (t.get("kind", ""), t.get("short_name", ""))
        ):
            s = target_data.get("summary") or {}
            lines.append(
                "| "
                + " | ".join(
                    [
                        f"`{_md_escape(group_name)}`",
                        f"`{_md_escape(target_data.get('short_name', ''))}`",
                        _md_escape(target_data.get("kind", "")),
                        str(s.get("critical", 0)),
                        str(s.get("high", 0)),
                        str(s.get("medium", 0)),
                        str(s.get("low", 0)),
                        str(s.get("unknown", 0)),
                        str(s.get("fixable_by_lock_update", 0)),
                        str(s.get("whitelisted", 0)),
                        str(s.get("patched", 0)),
                        str(s.get("errors", 0)),
                        f"[details]({target_data.get('detail_readme', '')})",
                    ]
                )
                + " |"
            )
    lines.append("")

    affected_map = unified.get("affected_targets") or {}
    if unified.get("scan_strategy") == "union" and affected_map:
        lines.extend(
            [
                "### By Affected Machine / Output",
                "",
                "| Machine / Output | Active | Critical | High | Medium | Low | Unknown | Fixable | Whitelisted |",
                "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
            ]
        )
        for label in sorted(affected_map.keys(), key=_affected_sort_key):
            s = affected_map[label] or {}
            lines.append(
                "| "
                + " | ".join(
                    [
                        f"`{_md_escape(label)}`",
                        str(s.get("active_total", 0)),
                        str(s.get("critical", 0)),
                        str(s.get("high", 0)),
                        str(s.get("medium", 0)),
                        str(s.get("low", 0)),
                        str(s.get("unknown", 0)),
                        str(s.get("fixable_by_lock_update", 0)),
                        str(s.get("whitelisted", 0)),
                    ]
                )
                + " |"
            )
        lines.append("")

    if all_errors:
        lines.extend(["## Scan Errors", ""])
        for group_name, target_name, message in all_errors:
            lines.append(
                f"- **`{_md_escape(group_name)}` / `{_md_escape(target_name)}`:** "
                f"{_md_escape(message)}"
            )
        lines.append("")

    all_findings = list(unified.get("findings") or [])
    active = [
        f
        for f in all_findings
        if not f.get("whitelisted")
        and SEVERITY_RANK.get(str(f.get("severity", "unknown")), 0) >= min_rank
    ]
    whitelisted = [f for f in all_findings if f.get("whitelisted")]

    fixable = [f for f in active if f.get("actionability") == "fixable_by_lock_update"]
    in_unstable = [f for f in active if f.get("actionability") == "fixed_in_unstable"]

    lines.extend(
        [
            "## Actionable Now (Fixed by `nix flake update`)",
            "",
        ]
    )
    lines.extend(_format_finding_table(fixable))

    lines.extend(
        [
            "## Fixed in `nixos-unstable` (Stable Hosts)",
            "",
        ]
    )
    lines.extend(_format_finding_table(in_unstable))

    lines.extend(["## Active Findings by Severity", ""])
    for sev in SEVERITY_ORDER:
        if SEVERITY_RANK[sev] < min_rank:
            continue
        bucket = [f for f in active if f.get("severity") == sev]
        if not bucket:
            continue
        lines.extend([f"### {sev.capitalize()} ({len(bucket)})", ""])
        lines.extend(_format_finding_table(bucket))
    if not active:
        lines.extend(["_No active findings at or above the configured threshold._", ""])

    lines.extend(
        [
            "## Whitelisted & Patched Summary",
            "",
            f"- **Whitelisted (from triage file):** {len(whitelisted)}",
            f"- **Suppressed by Nix derivation patch evidence:** {summary.get('patched', 0)}",
            "",
            "Per-target derivation patch evidence and enrichment tables live under `details/`.",
            "",
        ]
    )
    return "\n".join(lines)


def evaluate_exit_code(
    unified: Mapping[str, Any],
    *,
    fail_on: str | None = None,
    fail_on_actionable: bool = False,
) -> int:
    """Return 0 (pass) or 2 (threshold triggered)."""
    if fail_on is None and not fail_on_actionable:
        return 0
    for f in unified.get("findings") or []:
        if f.get("whitelisted"):
            continue
        if fail_on_actionable and f.get("actionability") == "fixable_by_lock_update":
            return 2
        if fail_on is not None:
            if fail_on == "any":
                return 2
            threshold = SEVERITY_RANK.get(fail_on, 0)
            if SEVERITY_RANK.get(str(f.get("severity", "unknown")), 0) >= threshold:
                return 2
    return 0


def run_scan_phase(args: argparse.Namespace) -> dict[str, Any]:
    """Execute Phase 1 (token-free scan) and write unified findings.json."""
    repo = detect_repo_root(args.repo)
    out_dir = (args.out or (repo / DEFAULT_OUT_REL)).resolve()
    raw_dir = out_dir / "raw"
    raw_dir.mkdir(parents=True, exist_ok=True)
    # Remove stale raw artifacts from prior runs so report never mixes generations.
    for old_file in raw_dir.iterdir():
        if old_file.is_file():
            old_file.unlink()

    triage_path: Path | None = None
    triage_data: TriageData | None = None
    if args.triage is not None:
        triage_path = args.triage.resolve()
        triage_data = load_triage_yaml(triage_path)
    else:
        candidate = repo / DEFAULT_TRIAGE_REL
        if candidate.is_file():
            triage_path = candidate.resolve()
            triage_data = load_triage_yaml(triage_path)

    discovered = discover_all_targets(
        repo=repo,
        system=args.system,
        only=args.only,
        exclude=args.exclude,
    )
    if not discovered:
        raise CveError("No flake targets matched the current discovery/filter rules.")

    use_union = not args.per_target and not args.only and not args.exclude
    members_by_attr: dict[str, list[TargetSpec]] = {}
    if use_union:
        union_channels = eval_union_closures(repo, args.system)
        if union_channels:
            targets, members_by_attr = plan_union_targets(
                repo, args.system, union_channels, discovered
            )
            scan_strategy = "union"
        else:
            targets = discovered
            scan_strategy = "per-target"
    else:
        targets = discovered
        scan_strategy = "per-target"

    relock_enabled = not args.no_relock
    runs = plan_scan_runs(targets, sarif=args.sarif, relock=relock_enabled)
    scan_env = _strip_token_env(os.environ)

    scanner_bin = "flakevuln" if relock_enabled else "flakevuln-pinned"
    if shutil.which(scanner_bin) is None:
        raise CveError(f"Required executable not found on PATH: {scanner_bin}")

    run_records: list[dict[str, Any]] = []
    sarif_files: list[Path] = []

    with tempfile.TemporaryDirectory(prefix="nixfiles-cve-") as tmpdir:
        whitelist_csv: Path | None = None
        if triage_data is not None and triage_data.entries:
            whitelist_csv = write_triage_csv(
                triage_data, Path(tmpdir) / "manual_analysis.csv"
            )

        with scanner_cache_lock(scan_env):
            for run_spec in runs:
                raw_json_path = raw_dir / f"{run_spec.run_id}.json"
                if relock_enabled:
                    cmd = [
                        "flakevuln",
                        "scan",
                        "-f",
                        run_spec.flakeref,
                        "--input-name",
                        run_spec.input_name,
                        "--findings",
                        str(raw_json_path),
                        "--verbose",
                        str(args.verbose),
                    ]
                    if run_spec.unstable_ref:
                        cmd.extend(["--unstable-ref", run_spec.unstable_ref])
                else:
                    cmd = [
                        "flakevuln-pinned",
                        "-f",
                        run_spec.flakeref,
                        "--input-name",
                        run_spec.input_name,
                        "--findings",
                        str(raw_json_path),
                        "--verbose",
                        str(args.verbose),
                    ]

                for target in run_spec.targets:
                    cmd.extend(["-t", target.target_attr])
                if whitelist_csv is not None:
                    cmd.extend(["-w", str(whitelist_csv)])
                if args.strict_scanner:
                    cmd.append("--strict-scanner")

                sarif_rel: str | None = None
                if args.sarif:
                    sarif_path = raw_dir / f"{run_spec.run_id}.sarif"
                    cmd.extend(
                        [
                            "--sarif",
                            str(sarif_path),
                            "--sarif-location",
                            run_spec.sarif_location or "flake.nix",
                        ]
                    )
                    sarif_files.append(sarif_path)
                    sarif_rel = f"raw/{run_spec.run_id}.sarif"

                proc = subprocess.run(cmd, check=False, env=scan_env)
                if proc.returncode != 0:
                    raise CveError(
                        f"Scan failed for {run_spec.run_id} (exit {proc.returncode})."
                    )
                if not raw_json_path.is_file():
                    raise CveError(
                        f"Expected findings file was not created: {raw_json_path}"
                    )
                raw = json.loads(raw_json_path.read_text(encoding="utf-8"))
                run_members: list[TargetSpec] = []
                for t in run_spec.targets:
                    if t.kind == "union":
                        run_members.extend(members_by_attr.get(t.target_attr, []))
                member_labels = sorted(
                    {member_label_for_target(m, repo) for m in run_members}
                )
                drv_to_members: dict[str, set[str]] = {}
                if run_members:
                    member_drvs = _resolve_member_drvs(
                        repo, args.system, run_members, channel=run_spec.input_name
                    )
                    drv_to_members = build_drv_to_members(member_drvs)
                run_records.append(
                    {
                        "run_id": run_spec.run_id,
                        "group": run_spec.group,
                        "flakeref": run_spec.flakeref,
                        "input_name": run_spec.input_name,
                        "unstable_ref": run_spec.unstable_ref,
                        "raw": raw,
                        "raw_rel": f"raw/{run_spec.run_id}.json",
                        "sarif_rel": sarif_rel,
                        "member_labels": member_labels,
                        "drv_to_members": drv_to_members,
                        "target_meta": {
                            t.target_attr: {
                                "kind": t.kind,
                                "short_name": t.short_name,
                                "label": member_label_for_target(t, repo),
                            }
                            for t in run_spec.targets
                        },
                    }
                )

    git_rev, git_dirty = get_git_info(repo)
    triage_label = (
        triage_path.relative_to(repo).as_posix()
        if triage_path is not None and triage_path.is_relative_to(repo)
        else (str(triage_path) if triage_path is not None else None)
    )
    unified = aggregate_findings(
        repo=repo,
        git_rev=git_rev,
        git_dirty=git_dirty,
        relock_enabled=relock_enabled,
        triage_file=triage_label,
        run_records=run_records,
        scan_strategy=scan_strategy,
    )

    findings_path = out_dir / "findings.json"
    tmp_path = out_dir / ".findings.json.tmp"
    tmp_path.write_text(json.dumps(unified, indent=2) + "\n", encoding="utf-8")
    tmp_path.replace(findings_path)

    if args.sarif:
        merge_sarif_files(
            sarif_files,
            out_dir / "vulns.sarif",
            run_records=run_records,
            unified=unified,
        )

    print(f"Wrote unified findings: {findings_path}")
    return unified


def resolve_nixprs_enabled(args: argparse.Namespace) -> bool:
    """Return True when --nixprs enrichment is enabled and not overridden."""
    return bool(getattr(args, "nixprs", False)) and not bool(
        getattr(args, "no_nixprs", False)
    )


def resolve_nixprs_exclude_packages(args: argparse.Namespace) -> list[str]:
    """Return deduplicated package exclusions for --nixprs lookups."""
    packages: list[str] = []
    if not bool(getattr(args, "nixprs_include_linux", False)):
        packages.extend(DEFAULT_NIXPRS_EXCLUDE_PACKAGES)
    for pkg in getattr(args, "nixprs_exclude_package", []) or []:
        text = str(pkg).strip()
        if text and text not in packages:
            packages.append(text)
    return packages


def run_report_phase(args: argparse.Namespace) -> dict[str, Any]:
    """Execute Phase 2 (report rendering + enrichment) from findings.json."""
    nixprs_enabled = resolve_nixprs_enabled(args)
    nixprs_excludes = resolve_nixprs_exclude_packages(args)
    nixtracker_enabled = not args.no_nixtracker

    token = resolve_github_token(os.environ)
    if nixprs_enabled and not token:
        sys.stderr.write(GH_TOKEN_HELP)
        raise CveError("Missing GH_TOKEN for --nixprs enrichment.")

    repo = detect_repo_root(args.repo)
    out_dir = (args.out or (repo / DEFAULT_OUT_REL)).resolve()
    findings_path = out_dir / "findings.json"
    if not findings_path.is_file():
        raise CveError(
            f"Missing unified findings file: {findings_path} (run `cve-scan` first)."
        )
    unified = json.loads(findings_path.read_text(encoding="utf-8"))

    if shutil.which("flakevuln") is None:
        raise CveError("Required executable not found on PATH: flakevuln")

    details_root = out_dir / "details"
    if details_root.exists():
        shutil.rmtree(details_root)
    details_root.mkdir(parents=True, exist_ok=True)

    report_env = dict(os.environ)
    if nixprs_enabled:
        report_env["GH_TOKEN"] = token

    for group_data in (unified.get("groups") or {}).values():
        for run_info in group_data.get("runs") or []:
            run_id = run_info["run_id"]
            raw_path = out_dir / run_info["raw_file"]
            if not raw_path.is_file():
                raise CveError(f"Missing raw findings file: {raw_path}")
            detail_dir = details_root / run_id
            cmd = [
                "flakevuln",
                "report",
                "--findings",
                str(raw_path),
                "--outdir",
                str(detail_dir),
                "--verbose",
                str(args.verbose),
            ]
            if nixprs_enabled:
                cmd.append("--nixprs")
                for pkg in nixprs_excludes:
                    cmd.extend(["--nixprs-exclude-package", pkg])
            if nixtracker_enabled:
                cmd.append("--nixtracker")
            proc = subprocess.run(cmd, check=False, env=report_env)
            if proc.returncode != 0:
                raise CveError(
                    f"Report rendering failed for {run_id} (exit {proc.returncode})."
                )

    report_md = render_report_md(unified, min_severity=args.min_severity)
    report_path = out_dir / "report.md"
    tmp_path = out_dir / ".report.md.tmp"
    tmp_path.write_text(report_md, encoding="utf-8")
    tmp_path.replace(report_path)

    print(f"Wrote Markdown report: {report_path}")
    return unified


def _sarif_result_severity(result: Mapping[str, Any]) -> str:
    """Return canonical severity for a SARIF result."""
    props = result.get("properties")
    if isinstance(props, Mapping):
        sev = normalize_severity(props.get("severity"))
        if sev != "unknown":
            return sev
    level = _cell_str(result.get("level")).lower()
    return _SARIF_LEVEL_SEVERITY.get(level, "unknown")


def filter_sarif_document(
    sarif: Mapping[str, Any],
    *,
    min_severity: str = "unknown",
    exclude_packages: Sequence[str] = (),
) -> dict[str, Any]:
    """Filter SARIF results in memory, pruning unused rules and remapping ruleIndex.

    Empty runs are preserved intact with their `automationDetails.id` so GitHub
    Code Scanning automatically closes previously open alerts for that category.
    """
    doc = copy.deepcopy(dict(sarif))
    min_rank = SEVERITY_RANK.get(min_severity, 0)
    excluded = {str(p).strip() for p in exclude_packages if str(p).strip()}

    for run in doc.get("runs") or []:
        if not isinstance(run, dict):
            continue
        kept_results: list[dict[str, Any]] = []
        referenced_rule_ids: set[str] = set()
        for result in run.get("results") or []:
            if not isinstance(result, dict):
                continue
            props = result.get("properties")
            pkg = _cell_str(props.get("package")) if isinstance(props, Mapping) else ""
            if pkg and pkg in excluded:
                continue
            sev = _sarif_result_severity(result)
            if SEVERITY_RANK.get(sev, 0) < min_rank:
                continue
            kept_results.append(result)
            rule_id = _cell_str(result.get("ruleId"))
            if rule_id:
                referenced_rule_ids.add(rule_id)

        tool = run.get("tool")
        driver = tool.get("driver") if isinstance(tool, dict) else None
        if isinstance(driver, dict) and isinstance(driver.get("rules"), list):
            new_rules = [
                rule
                for rule in driver["rules"]
                if isinstance(rule, dict)
                and _cell_str(rule.get("id")) in referenced_rule_ids
            ]
            driver["rules"] = new_rules
            new_index = {
                _cell_str(rule.get("id")): idx for idx, rule in enumerate(new_rules)
            }
            for result in kept_results:
                rule_id = _cell_str(result.get("ruleId"))
                if rule_id in new_index:
                    result["ruleIndex"] = new_index[rule_id]
                else:
                    result.pop("ruleIndex", None)

        run["results"] = kept_results

    return doc


def encode_sarif_gzip(sarif: Mapping[str, Any]) -> bytes:
    """Encode a SARIF mapping as deterministic compact gzip bytes."""
    raw = json.dumps(sarif, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    return gzip.compress(raw, mtime=0)


def _run_category_id(run: Mapping[str, Any]) -> str:
    auto = run.get("automationDetails")
    if isinstance(auto, Mapping):
        return _cell_str(auto.get("id"))
    return ""


def _make_sarif_envelope(
    base: Mapping[str, Any], runs: Sequence[Mapping[str, Any]]
) -> dict[str, Any]:
    return {
        "$schema": base.get("$schema", SARIF_SCHEMA_URL),
        "version": base.get("version", "2.1.0"),
        "runs": list(runs),
    }


def prepare_sarif_batches(
    sarif: Mapping[str, Any],
    *,
    max_runs: int = GITHUB_SARIF_MAX_RUNS,
    max_gzip_bytes: int = GITHUB_SARIF_MAX_GZIP_BYTES,
) -> list[tuple[dict[str, Any], bytes]]:
    """Validate GitHub Code Scanning limits and partition runs into upload batches."""
    raw_runs = sarif.get("runs")
    if not isinstance(raw_runs, list) or not raw_runs:
        raise CveError("SARIF document contains no runs to upload.")

    runs = [copy.deepcopy(r) for r in raw_runs if isinstance(r, dict)]
    if not runs:
        raise CveError("SARIF document contains no valid run objects to upload.")

    seen_categories: set[str] = set()
    for idx, run in enumerate(runs, start=1):
        category_id = _run_category_id(run)
        if not category_id:
            category_id = (
                "nixfiles-cve/default/"
                if len(runs) == 1
                else f"nixfiles-cve/run-{idx}/"
            )
            run["automationDetails"] = {"id": category_id}
        if category_id in seen_categories:
            raise CveError(
                f"Duplicate SARIF automationDetails.id '{category_id}' would collide "
                "on GitHub Code Scanning."
            )
        seen_categories.add(category_id)

        result_count = len(run.get("results") or [])
        if result_count > GITHUB_SARIF_HARD_MAX_RESULTS:
            raise CveError(
                f"SARIF run '{category_id}' has {result_count} results, exceeding "
                f"GitHub Code Scanning's hard limit of {GITHUB_SARIF_HARD_MAX_RESULTS}. "
                "Filter with --min-severity or --exclude-package linux."
            )
        if result_count > GITHUB_SARIF_SOFT_MAX_RESULTS:
            print(
                f"Warning: SARIF run '{category_id}' has {result_count} results, "
                f"exceeding GitHub Code Scanning's soft limit of "
                f"{GITHUB_SARIF_SOFT_MAX_RESULTS} (only top severity results are kept).",
                file=sys.stderr,
            )

    full_doc = _make_sarif_envelope(sarif, runs)
    full_gz = encode_sarif_gzip(full_doc)
    if len(runs) <= max_runs and len(full_gz) <= max_gzip_bytes:
        return [(full_doc, full_gz)]

    batches: list[tuple[dict[str, Any], bytes]] = []
    current_runs: list[dict[str, Any]] = []
    for run in runs:
        single_doc = _make_sarif_envelope(sarif, [run])
        single_gz = encode_sarif_gzip(single_doc)
        if len(single_gz) > max_gzip_bytes:
            category_id = _run_category_id(run)
            raise CveError(
                f"SARIF run '{category_id}' gzipped size ({len(single_gz)} bytes) "
                f"exceeds upload limit ({max_gzip_bytes} bytes). "
                "Filter with --min-severity or --exclude-package linux."
            )
        if current_runs:
            candidate_runs = [*current_runs, run]
            candidate_doc = _make_sarif_envelope(sarif, candidate_runs)
            candidate_gz = encode_sarif_gzip(candidate_doc)
            if len(candidate_runs) <= max_runs and len(candidate_gz) <= max_gzip_bytes:
                current_runs = candidate_runs
                continue
            prev_doc = _make_sarif_envelope(sarif, current_runs)
            batches.append((prev_doc, encode_sarif_gzip(prev_doc)))
        current_runs = [run]

    if current_runs:
        final_doc = _make_sarif_envelope(sarif, current_runs)
        batches.append((final_doc, encode_sarif_gzip(final_doc)))
    return batches


def parse_github_repo(url: str) -> str:
    """Parse a GitHub remote URL or 'owner/repo' string into 'owner/repo'."""
    text = url.strip()
    if not text:
        raise CveError("Empty GitHub repository URL.")
    path = ""
    for prefix in (
        "https://github.com/",
        "http://github.com/",
        "ssh://git@github.com/",
        "git@github.com:",
    ):
        if text.startswith(prefix):
            path = text[len(prefix) :]
            break
    if not path:
        if "://" in text or "@" in text:
            raise CveError(f"Unsupported GitHub repository URL: {url}")
        path = text
    path = path.rstrip("/")
    path = path.removesuffix(".git")
    parts = path.split("/")
    if len(parts) != 2 or not all(
        part and _GITHUB_SEGMENT_RE.fullmatch(part) for part in parts
    ):
        raise CveError(
            f"Invalid GitHub repository '{url}' (expected 'owner/repo' or GitHub URL)."
        )
    return f"{parts[0]}/{parts[1]}"


def detect_github_repo(repo: Path) -> str:
    """Resolve 'owner/repo' from the git 'origin' remote."""
    try:
        proc = subprocess.run(
            ["git", "-C", str(repo), "remote", "get-url", "origin"],
            check=True,
            capture_output=True,
            text=True,
        )
    except (OSError, subprocess.CalledProcessError) as err:
        raise CveError(
            f"Could not detect git 'origin' remote in {repo}. Pass --github-repo owner/repo."
        ) from err
    return parse_github_repo(proc.stdout.strip())


def detect_git_ref(repo: Path) -> str:
    """Return full git ref (e.g. refs/heads/main) or fail on detached HEAD."""
    try:
        proc = subprocess.run(
            ["git", "-C", str(repo), "symbolic-ref", "HEAD"],
            check=True,
            capture_output=True,
            text=True,
        )
    except (OSError, subprocess.CalledProcessError) as err:
        raise CveError(
            f"Could not determine current git ref in {repo} (detached HEAD?). "
            "Pass --ref refs/heads/<branch> explicitly."
        ) from err
    ref = proc.stdout.strip()
    if not ref.startswith("refs/"):
        raise CveError(
            f"Unexpected git ref '{ref}' in {repo}. Pass --ref refs/heads/<branch>."
        )
    return ref


def _extract_github_error_message(body_bytes: bytes) -> str:
    text = body_bytes.decode("utf-8", errors="replace").strip()
    if not text:
        return ""
    try:
        parsed = json.loads(text)
    except json.JSONDecodeError:
        return text
    if isinstance(parsed, dict):
        msg = _cell_str(parsed.get("message"))
        errors = parsed.get("errors")
        if isinstance(errors, list) and errors:
            return f"{msg}: {errors}" if msg else str(errors)
        return msg or text
    return text


def _retry_after_seconds(headers: Any, default_delay: float) -> float:
    if headers is None:
        return default_delay
    raw = headers.get("Retry-After")
    if raw is None:
        return default_delay
    try:
        val = float(str(raw).strip())
        return max(0.0, min(val, 60.0))
    except ValueError:
        return default_delay


def _github_request_json(
    url: str,
    *,
    token: str,
    method: str = "GET",
    payload: Mapping[str, Any] | None = None,
    max_attempts: int = 3,
    sleep_fn: Callable[[float], None] = time.sleep,
) -> tuple[int, dict[str, Any]]:
    headers = {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": GITHUB_API_VERSION,
        "User-Agent": "nixfiles-cve-upload",
    }
    data: bytes | None = None
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"

    last_err: Exception | None = None
    for attempt in range(1, max_attempts + 1):
        req = urllib.request.Request(url, data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=60) as resp:
                status = int(getattr(resp, "status", resp.getcode()))
                raw_body = resp.read().decode("utf-8", errors="replace").strip()
                if not raw_body:
                    return status, {}
                parsed = json.loads(raw_body)
                return status, parsed if isinstance(parsed, dict) else {"data": parsed}
        except urllib.error.HTTPError as err:
            body_bytes = err.read() if hasattr(err, "read") else b""
            detail = _extract_github_error_message(body_bytes)
            if err.code in _TRANSIENT_HTTP_CODES and attempt < max_attempts:
                delay = _retry_after_seconds(err.headers, float(2**attempt))
                sleep_fn(delay)
                last_err = err
                continue
            if err.code == 401:
                raise CveError(
                    "GitHub API returned 401 Unauthorized (token expired or revoked). "
                    "Rotate it with `ragenix -e secrets/encrypted/cve-github-token.age` "
                    f"and run `nh os switch .`. Details: {detail}"
                ) from err
            if err.code == 403:
                raise CveError(
                    "GitHub API returned 403 Forbidden. Ensure the fine-grained PAT "
                    "has repository access to the target repo and 'Code scanning alerts: "
                    f"Read and write' (security_events: write). Details: {detail}"
                ) from err
            if err.code == 404:
                raise CveError(
                    "GitHub API returned 404 Not Found. Check that the repository exists, "
                    "Code Scanning is enabled, and the token grants access to it. "
                    f"Details: {detail}"
                ) from err
            raise CveError(
                f"GitHub API request {method} {url} failed with HTTP {err.code}: {detail}"
            ) from err
        except (urllib.error.URLError, TimeoutError, OSError) as err:
            last_err = err
            if attempt < max_attempts:
                sleep_fn(float(2**attempt))
                continue
            raise CveError(
                f"GitHub API request {method} {url} failed after {max_attempts} attempts: {err}"
            ) from err

    raise CveError(f"GitHub API request {method} {url} failed: {last_err}")


def upload_sarif_batch(
    *,
    api_base: str,
    github_repo: str,
    commit_sha: str,
    ref: str,
    started_at: str,
    gz_payload: bytes,
    token: str,
    wait: bool = True,
    wait_timeout: int = DEFAULT_UPLOAD_WAIT_TIMEOUT,
    tool_name: str = "vulnxscan",
    sleep_fn: Callable[[float], None] = time.sleep,
) -> dict[str, Any]:
    """Upload one gzipped SARIF batch and optionally poll until processing completes."""
    base = api_base.rstrip("/")
    upload_url = f"{base}/repos/{github_repo}/code-scanning/sarifs"
    body = {
        "commit_sha": commit_sha,
        "ref": ref,
        "sarif": base64.b64encode(gz_payload).decode("ascii"),
        "started_at": started_at,
        "tool_name": tool_name,
        "validate": True,
    }
    _, resp = _github_request_json(
        upload_url,
        token=token,
        method="POST",
        payload=body,
        sleep_fn=sleep_fn,
    )
    sarif_id = _cell_str(resp.get("id"))
    status_url = _cell_str(resp.get("url"))
    if not status_url and sarif_id:
        status_url = f"{base}/repos/{github_repo}/code-scanning/sarifs/{sarif_id}"
    if not wait or not status_url:
        return {
            "id": sarif_id,
            "url": status_url,
            "processing_status": "pending",
        }

    deadline = time.monotonic() + max(1, wait_timeout)
    intervals = (2.0, 3.0, 5.0)
    poll_idx = 0
    while True:
        sleep_fn(intervals[min(poll_idx, len(intervals) - 1)])
        poll_idx += 1
        _, status_resp = _github_request_json(
            status_url,
            token=token,
            method="GET",
            sleep_fn=sleep_fn,
        )
        proc_status = _cell_str(status_resp.get("processing_status")).lower()
        if proc_status == "complete":
            result = dict(status_resp)
            result.setdefault("id", sarif_id)
            result.setdefault("url", status_url)
            return result
        if proc_status == "failed":
            errors = status_resp.get("errors") or []
            raise CveError(
                f"GitHub Code Scanning failed to process SARIF '{sarif_id}': "
                f"{'; '.join(str(e) for e in errors) if errors else status_resp}"
            )
        if time.monotonic() >= deadline:
            raise CveError(
                f"Timed out after {wait_timeout}s waiting for GitHub Code Scanning "
                f"to process SARIF '{sarif_id}' ({status_url})."
            )


def run_upload_phase(args: argparse.Namespace) -> dict[str, Any]:
    """Filter, batch, validate, and upload vulns.sarif to GitHub Code Scanning."""
    repo = detect_repo_root(args.repo)
    out_dir = (args.out or (repo / DEFAULT_OUT_REL)).resolve()
    sarif_path = (args.sarif_file or (out_dir / "vulns.sarif")).resolve()
    if not sarif_path.is_file():
        raise CveError(
            f"SARIF file not found: {sarif_path} (run `cve-scan --sarif` first)."
        )

    findings_meta: dict[str, Any] = {}
    findings_path = out_dir / "findings.json"
    if findings_path.is_file():
        try:
            loaded = json.loads(findings_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                findings_meta = loaded
        except (OSError, json.JSONDecodeError) as err:
            raise CveError(f"Failed to read {findings_path}: {err}") from err

    if findings_meta.get("git_dirty") is True and not args.allow_dirty:
        raise CveError(
            f"Refusing to upload SARIF generated from a dirty git worktree "
            f"({findings_path}). Commit your changes first or pass --allow-dirty."
        )

    github_repo = (
        parse_github_repo(args.github_repo)
        if args.github_repo
        else detect_github_repo(repo)
    )
    commit_sha = (
        _cell_str(args.commit_sha)
        or _cell_str(findings_meta.get("git_rev"))
        or get_git_info(repo)[0]
    )
    if not _COMMIT_SHA_RE.fullmatch(commit_sha):
        raise CveError(
            f"Invalid or missing commit SHA '{commit_sha}' (expected 40 hex chars). "
            "Pass --commit-sha <sha>."
        )
    ref = _cell_str(args.ref) or detect_git_ref(repo)
    if not ref.startswith("refs/"):
        raise CveError(
            f"Invalid git ref '{ref}' (expected full ref like 'refs/heads/main')."
        )
    started_at = _cell_str(findings_meta.get("generated_at")) or _utc_now_iso()

    try:
        raw_sarif = json.loads(sarif_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as err:
        raise CveError(f"Failed to parse SARIF file {sarif_path}: {err}") from err
    if not isinstance(raw_sarif, dict):
        raise CveError(f"SARIF file {sarif_path} must contain a JSON object.")

    filtered = filter_sarif_document(
        raw_sarif,
        min_severity=args.min_severity,
        exclude_packages=args.exclude_package,
    )
    batches = prepare_sarif_batches(filtered)

    categories: list[dict[str, Any]] = []
    for batch_idx, (batch_doc, gz_bytes) in enumerate(batches, start=1):
        for run in batch_doc.get("runs") or []:
            categories.append(
                {
                    "batch": batch_idx,
                    "category": _run_category_id(run),
                    "results": len(run.get("results") or []),
                }
            )
    total_results = sum(item["results"] for item in categories)
    total_gzip_bytes = sum(len(gz) for _, gz in batches)

    print(
        f"Prepared {len(batches)} SARIF upload batch(es) for {github_repo} "
        f"({ref} @ {commit_sha[:12]}): {total_results} alert(s), "
        f"{total_gzip_bytes} bytes gzipped."
    )
    for item in categories:
        print(
            f"  - batch {item['batch']}: {item['category']} "
            f"({item['results']} alert(s))"
        )

    summary: dict[str, Any] = {
        "github_repo": github_repo,
        "ref": ref,
        "commit_sha": commit_sha,
        "started_at": started_at,
        "sarif_file": str(sarif_path),
        "batches": len(batches),
        "total_results": total_results,
        "total_gzip_bytes": total_gzip_bytes,
        "categories": categories,
        "uploads": [],
    }

    if args.dry_run:
        print("Dry run complete; skipping GitHub Code Scanning upload.")
        return summary

    token = resolve_github_token(os.environ)
    if not token:
        sys.stderr.write(UPLOAD_TOKEN_HELP)
        raise CveError("Missing GH_TOKEN for GitHub Code Scanning upload.")

    for batch_idx, (_, gz_bytes) in enumerate(batches, start=1):
        res = upload_sarif_batch(
            api_base=GITHUB_API_BASE,
            github_repo=github_repo,
            commit_sha=commit_sha,
            ref=ref,
            started_at=started_at,
            gz_payload=gz_bytes,
            token=token,
            wait=not args.no_wait,
            wait_timeout=args.wait_timeout,
        )
        summary["uploads"].append(res)
        analyses_url = _cell_str(res.get("analyses_url"))
        extra = f" ({analyses_url})" if analyses_url else ""
        print(
            f"Uploaded batch {batch_idx}/{len(batches)}: "
            f"sarif_id={res.get('id', '')} "
            f"processing_status={res.get('processing_status', 'unknown')}{extra}"
        )

    return summary


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Discover, scan, report, and upload CVE vulnerabilities across nixfiles "
            "and flakes/*/ using tiiuae/flakevuln."
        )
    )
    parser.add_argument(
        "mode",
        nargs="?",
        choices=("scan", "report", "run", "upload"),
        help="Execution mode (defaults based on invoked binary name).",
    )
    parser.add_argument(
        "--repo", type=Path, help="Repository root (default: git top-level or cwd)."
    )
    parser.add_argument(
        "--out",
        type=Path,
        help="Output directory (default: <repo>/output/cve-report).",
    )
    parser.add_argument(
        "--triage",
        type=Path,
        help="YAML triage file (default: <repo>/security/cve-triage.yaml if present).",
    )
    parser.add_argument(
        "--system",
        default=DEFAULT_SYSTEM,
        help=f"Nix system attribute to inspect (default: {DEFAULT_SYSTEM}).",
    )
    parser.add_argument(
        "--only",
        action="append",
        default=[],
        help="Repeatable glob filter matching group, flake, host/output, or target.",
    )
    parser.add_argument(
        "--exclude",
        action="append",
        default=[],
        help="Repeatable glob filter excluding matching targets.",
    )
    parser.add_argument(
        "--no-relock",
        action="store_true",
        help="Skip upstream re-lock and unstable comparisons (pinned flake.lock only).",
    )
    parser.add_argument(
        "--per-target",
        action="store_true",
        help=(
            "Scan every discovered host/package/devShell individually instead of "
            "using per-channel union closures."
        ),
    )
    parser.add_argument(
        "--sarif",
        action="store_true",
        help="Export merged SARIF 2.1.0 to <out>/vulns.sarif (scans 1 target per run).",
    )
    parser.add_argument(
        "--strict-scanner",
        action="store_true",
        help="Forward --strict-scanner to flakevuln.",
    )
    parser.add_argument(
        "--min-severity",
        choices=SEVERITY_ORDER,
        default="unknown",
        help="Minimum severity rendered in report.md (findings.json stays lossless).",
    )
    parser.add_argument(
        "--nixprs",
        action="store_true",
        help=(
            "Enable Nixpkgs PR link enrichment via GitHub Search API "
            "(requires GH_TOKEN; slow on large closures; enabled by default on "
            "titan's daily service)."
        ),
    )
    parser.add_argument(
        "--no-nixprs",
        action="store_true",
        help=(
            "Disable Nixpkgs PR link enrichment "
            "(default for interactive runs; overrides --nixprs)."
        ),
    )
    parser.add_argument(
        "--no-nixtracker",
        action="store_true",
        help="Disable tracker.security.nixos.org enrichment.",
    )
    parser.add_argument(
        "--nixprs-include-linux",
        action="store_true",
        help=(
            "Include linux kernel CVEs during --nixprs lookups "
            "(excluded by default because linux accounts for thousands of CVEs)."
        ),
    )
    parser.add_argument(
        "--nixprs-exclude-package",
        action="append",
        default=[],
        help=(
            "Repeatable package name to skip during --nixprs lookups "
            "(linux is excluded by default unless --nixprs-include-linux is passed)."
        ),
    )
    parser.add_argument(
        "--fail-on",
        choices=("critical", "high", "medium", "low", "any"),
        help="Exit 2 if unwhitelisted active findings meet or exceed severity.",
    )
    parser.add_argument(
        "--fail-on-actionable",
        action="store_true",
        help="Exit 2 if unwhitelisted active findings are fixed by lock update.",
    )
    parser.add_argument(
        "--sarif-file",
        type=Path,
        help="SARIF file to upload (default: <out>/vulns.sarif).",
    )
    parser.add_argument(
        "--github-repo",
        help="Target GitHub repository in owner/repo format (default: origin remote).",
    )
    parser.add_argument(
        "--ref",
        help="Full git ref for GitHub upload (default: current symbolic HEAD ref).",
    )
    parser.add_argument(
        "--commit-sha",
        help="40-character commit SHA for GitHub upload (default: findings.json git_rev).",
    )
    parser.add_argument(
        "--exclude-package",
        action="append",
        default=[],
        help="Repeatable package name to exclude during GitHub SARIF upload.",
    )
    parser.add_argument(
        "--allow-dirty",
        action="store_true",
        help="Allow uploading a SARIF report generated from a dirty git worktree.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Validate, filter, and batch SARIF without uploading or requiring GH_TOKEN.",
    )
    parser.add_argument(
        "--no-wait",
        action="store_true",
        help="Do not poll GitHub Code Scanning until SARIF processing completes.",
    )
    parser.add_argument(
        "--wait-timeout",
        type=int,
        default=DEFAULT_UPLOAD_WAIT_TIMEOUT,
        help=(
            "Seconds to wait for GitHub SARIF processing completion "
            f"(default: {DEFAULT_UPLOAD_WAIT_TIMEOUT})."
        ),
    )
    parser.add_argument(
        "--verbose",
        type=int,
        default=1,
        help="Verbosity passed to flakevuln (0-3, default: 1).",
    )
    return parser


def infer_default_mode(argv0: str) -> str:
    base = Path(argv0).name
    if base.endswith("cve-scan"):
        return "scan"
    if base.endswith("cve-report"):
        return "report"
    if base.endswith("cve-upload"):
        return "upload"
    return "run"


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    mode = args.mode or infer_default_mode(sys.argv[0])

    try:
        if mode == "upload":
            run_upload_phase(args)
            return 0
        if mode == "report":
            unified = run_report_phase(args)
        elif mode == "scan":
            unified = run_scan_phase(args)
        else:
            if resolve_nixprs_enabled(args) and not resolve_github_token(os.environ):
                sys.stderr.write(GH_TOKEN_HELP)
                raise CveError("Missing GH_TOKEN for --nixprs enrichment.")
            run_scan_phase(args)
            unified = run_report_phase(args)
    except CveError as err:
        print(str(err), file=sys.stderr)
        return 1

    return evaluate_exit_code(
        unified,
        fail_on=args.fail_on,
        fail_on_actionable=args.fail_on_actionable,
    )


if __name__ == "__main__":
    sys.exit(main())
