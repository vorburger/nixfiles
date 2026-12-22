#!/usr/bin/env python3
"""Aggregate per-repo offsite backup/check JSON state into a single Prometheus textfile."""

from __future__ import annotations

import argparse
import contextlib
import fcntl
import json
import os
import sys
from collections.abc import Iterator
from pathlib import Path
from typing import Any


def escape_label_value(val: str) -> str:
    """Escape a value for Prometheus text exposition label format."""
    return val.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def _load_json(path: Path) -> dict[str, Any]:
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    except (OSError, json.JSONDecodeError) as exc:
        print(
            f"backup-offsite-metrics: ignoring unreadable state {path}: {exc}",
            file=sys.stderr,
        )
        return {}
    return raw if isinstance(raw, dict) else {}


def write_atomic(path: Path, content: str, mode: int | None = None) -> None:
    """Atomically write content to path using a same-directory temp file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.parent / f".{path.name}.tmp.{os.getpid()}"
    try:
        with open(tmp_path, "w", encoding="utf-8") as fh:
            fh.write(content)
            fh.flush()
            os.fsync(fh.fileno())
        if mode is not None:
            os.chmod(tmp_path, mode)
        os.replace(tmp_path, path)
    except Exception:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def update_backup_state(
    prev: dict[str, Any],
    *,
    success: int,
    timestamp: int,
    duration: float,
    data_added: int | None = None,
    bytes_processed: int | None = None,
    repo_size: int | None = None,
    restore_size: int | None = None,
    snapshots: int | None = None,
) -> dict[str, Any]:
    """Return the updated backup state dict, preserving last success stats on failure."""
    state = dict(prev)
    state["last_run_timestamp_seconds"] = int(timestamp)
    state["last_run_success"] = 1 if success else 0
    state["duration_seconds"] = float(duration)

    if success:
        state["last_success_timestamp_seconds"] = int(timestamp)
        if data_added is not None:
            state["data_added_bytes"] = int(data_added)
        if bytes_processed is not None:
            state["bytes_processed"] = int(bytes_processed)
        if repo_size is not None:
            state["repo_size_bytes"] = int(repo_size)
        if restore_size is not None:
            state["repo_restore_size_bytes"] = int(restore_size)
        if snapshots is not None:
            state["snapshots_count"] = int(snapshots)

    return state


def update_check_state(
    prev: dict[str, Any],
    *,
    success: int,
    timestamp: int,
    duration: float,
) -> dict[str, Any]:
    """Return the updated check state dict, preserving last check success timestamp on failure."""
    state = dict(prev)
    state["last_check_run_timestamp_seconds"] = int(timestamp)
    state["last_check_success"] = 1 if success else 0
    state["check_duration_seconds"] = float(duration)

    if success:
        state["last_check_timestamp_seconds"] = int(timestamp)

    return state


def format_prometheus_metrics(
    backups: dict[str, dict[str, Any]],
    checks: dict[str, dict[str, Any]],
) -> str:
    """Render aggregated offsite backup and check metrics with each family declared once."""
    lines: list[str] = []

    def add_family(
        name: str,
        help_text: str,
        samples: list[tuple[str, str | int | float]],
    ) -> None:
        if not samples:
            return
        lines.append(f"# HELP {name} {help_text}")
        lines.append(f"# TYPE {name} gauge")
        for repo, value in samples:
            escaped = escape_label_value(repo)
            lines.append(f'{name}{{repo="{escaped}"}} {value}')

    backup_repos = sorted(backups)
    check_repos = sorted(checks)

    add_family(
        "backup_offsite_last_success_timestamp_seconds",
        "Unix timestamp of the last successful offsite backup run.",
        [
            (r, int(backups[r]["last_success_timestamp_seconds"]))
            for r in backup_repos
            if int(backups[r].get("last_success_timestamp_seconds", 0)) > 0
        ],
    )
    add_family(
        "backup_offsite_last_run_timestamp_seconds",
        "Unix timestamp of the last offsite backup attempt.",
        [
            (r, int(backups[r]["last_run_timestamp_seconds"]))
            for r in backup_repos
            if "last_run_timestamp_seconds" in backups[r]
        ],
    )
    add_family(
        "backup_offsite_last_run_success",
        "Whether the last offsite backup attempt succeeded (1 = success, 0 = failure).",
        [
            (r, int(backups[r]["last_run_success"]))
            for r in backup_repos
            if "last_run_success" in backups[r]
        ],
    )
    add_family(
        "backup_offsite_duration_seconds",
        "Duration in seconds of the last offsite backup attempt.",
        [
            (r, f"{float(backups[r]['duration_seconds']):.3f}")
            for r in backup_repos
            if "duration_seconds" in backups[r]
        ],
    )
    add_family(
        "backup_offsite_data_added_bytes",
        "Bytes added to the remote repository during the last successful backup.",
        [
            (r, int(backups[r]["data_added_bytes"]))
            for r in backup_repos
            if "data_added_bytes" in backups[r]
        ],
    )
    add_family(
        "backup_offsite_bytes_processed",
        "Bytes processed during the last successful backup.",
        [
            (r, int(backups[r]["bytes_processed"]))
            for r in backup_repos
            if "bytes_processed" in backups[r]
        ],
    )
    add_family(
        "backup_offsite_repo_size_bytes",
        "Total compressed/encrypted size in bytes of the remote repository (raw-data).",
        [
            (r, int(backups[r]["repo_size_bytes"]))
            for r in backup_repos
            if "repo_size_bytes" in backups[r]
        ],
    )
    add_family(
        "backup_offsite_repo_restore_size_bytes",
        "Logical restore size in bytes of the latest snapshot in the remote repository.",
        [
            (r, int(backups[r]["repo_restore_size_bytes"]))
            for r in backup_repos
            if "repo_restore_size_bytes" in backups[r]
        ],
    )
    add_family(
        "backup_offsite_snapshots_count",
        "Number of snapshots currently retained in the remote repository.",
        [
            (r, int(backups[r]["snapshots_count"]))
            for r in backup_repos
            if "snapshots_count" in backups[r]
        ],
    )
    add_family(
        "backup_offsite_last_check_timestamp_seconds",
        "Unix timestamp of the last successful offsite repository integrity check.",
        [
            (r, int(checks[r]["last_check_timestamp_seconds"]))
            for r in check_repos
            if int(checks[r].get("last_check_timestamp_seconds", 0)) > 0
        ],
    )
    add_family(
        "backup_offsite_last_check_run_timestamp_seconds",
        "Unix timestamp of the last offsite repository integrity check attempt.",
        [
            (r, int(checks[r]["last_check_run_timestamp_seconds"]))
            for r in check_repos
            if "last_check_run_timestamp_seconds" in checks[r]
        ],
    )
    add_family(
        "backup_offsite_last_check_success",
        "Whether the last offsite repository integrity check succeeded (1 = success, 0 = failure).",
        [
            (r, int(checks[r]["last_check_success"]))
            for r in check_repos
            if "last_check_success" in checks[r]
        ],
    )
    add_family(
        "backup_offsite_check_duration_seconds",
        "Duration in seconds of the last offsite repository integrity check attempt.",
        [
            (r, f"{float(checks[r]['check_duration_seconds']):.3f}")
            for r in check_repos
            if "check_duration_seconds" in checks[r]
        ],
    )

    return ("\n".join(lines) + "\n") if lines else ""


def render_from_dir(state_dir: Path, output_path: Path) -> None:
    """Aggregate all JSON state files in state_dir and atomically write output_path."""
    backups: dict[str, dict[str, Any]] = {}
    checks: dict[str, dict[str, Any]] = {}

    if state_dir.is_dir():
        for path in sorted(state_dir.glob("*-backup.json")):
            repo = path.name[: -len("-backup.json")]
            if repo:
                data = _load_json(path)
                if data:
                    backups[repo] = data
        for path in sorted(state_dir.glob("*-check.json")):
            repo = path.name[: -len("-check.json")]
            if repo:
                data = _load_json(path)
                if data:
                    checks[repo] = data

    content = format_prometheus_metrics(backups, checks)
    write_atomic(output_path, content, mode=0o644)


@contextlib.contextmanager
def _with_lock(state_dir: Path) -> Iterator[None]:
    state_dir.mkdir(parents=True, exist_ok=True)
    lock_path = state_dir / ".lock"
    with open(lock_path, "a+", encoding="utf-8") as fh:
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
        yield


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Aggregate per-repo offsite backup state into a Prometheus textfile."
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_backup = sub.add_parser("record-backup", help="Record a backup run result.")
    p_backup.add_argument("--state-dir", required=True, type=Path)
    p_backup.add_argument("--output", required=True, type=Path)
    p_backup.add_argument("--repo", required=True)
    p_backup.add_argument("--success", required=True, type=int, choices=[0, 1])
    p_backup.add_argument("--timestamp", required=True, type=int)
    p_backup.add_argument("--duration", required=True, type=float)
    p_backup.add_argument("--data-added", type=int, default=None)
    p_backup.add_argument("--bytes-processed", type=int, default=None)
    p_backup.add_argument("--repo-size", type=int, default=None)
    p_backup.add_argument("--restore-size", type=int, default=None)
    p_backup.add_argument("--snapshots", type=int, default=None)

    p_check = sub.add_parser("record-check", help="Record an integrity check result.")
    p_check.add_argument("--state-dir", required=True, type=Path)
    p_check.add_argument("--output", required=True, type=Path)
    p_check.add_argument("--repo", required=True)
    p_check.add_argument("--success", required=True, type=int, choices=[0, 1])
    p_check.add_argument("--timestamp", required=True, type=int)
    p_check.add_argument("--duration", required=True, type=float)

    p_render = sub.add_parser("render", help="Render textfile from existing state.")
    p_render.add_argument("--state-dir", required=True, type=Path)
    p_render.add_argument("--output", required=True, type=Path)

    args = parser.parse_args(argv)
    state_dir: Path = args.state_dir
    output_path: Path = args.output

    with _with_lock(state_dir):
        if args.command == "record-backup":
            state_file = state_dir / f"{args.repo}-backup.json"
            prev = _load_json(state_file)
            updated = update_backup_state(
                prev,
                success=args.success,
                timestamp=args.timestamp,
                duration=args.duration,
                data_added=args.data_added,
                bytes_processed=args.bytes_processed,
                repo_size=args.repo_size,
                restore_size=args.restore_size,
                snapshots=args.snapshots,
            )
            write_atomic(
                state_file, json.dumps(updated, sort_keys=True) + "\n", mode=0o640
            )
        elif args.command == "record-check":
            state_file = state_dir / f"{args.repo}-check.json"
            prev = _load_json(state_file)
            updated = update_check_state(
                prev,
                success=args.success,
                timestamp=args.timestamp,
                duration=args.duration,
            )
            write_atomic(
                state_file, json.dumps(updated, sort_keys=True) + "\n", mode=0o640
            )

        render_from_dir(state_dir, output_path)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
