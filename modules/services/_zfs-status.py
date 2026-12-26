#!/usr/bin/env python3
"""Export ZFS vdev error and scrub metrics for Prometheus textfile collector.

Collects per-vdev READ/WRITE/CKSUM error counters, leaf vdev states, pool known
error counts, and scrub status/timestamps via OpenZFS `zpool status -j --json-int`.
"""

from __future__ import annotations

import argparse
import json
import os
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any


def _parse_int(value: Any) -> int:
    if value is None or value == "":
        return 0
    if isinstance(value, bool):
        return int(value)
    if isinstance(value, int):
        return value
    try:
        return int(value)
    except (TypeError, ValueError):
        return 0


def escape_label_value(val: str) -> str:
    """Escape a value for Prometheus text exposition label format."""
    return val.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def extract_leaf_vdevs(vdevs_map: dict[str, Any]) -> list[dict[str, Any]]:
    """Recursively collect leaf vdevs from a zpool status JSON vdevs tree."""
    leaves: list[dict[str, Any]] = []
    for key, node in vdevs_map.items():
        if not isinstance(node, dict):
            continue
        children = node.get("vdevs")
        if isinstance(children, dict) and children:
            leaves.extend(extract_leaf_vdevs(children))
            continue
        vdev_type = str(node.get("vdev_type", "unknown"))
        if vdev_type == "root":
            continue
        leaves.append(
            {
                "name": str(node.get("name", key)),
                "vdev_type": vdev_type,
                "state": str(node.get("state", "UNKNOWN")),
                "read_errors": _parse_int(node.get("read_errors")),
                "write_errors": _parse_int(node.get("write_errors")),
                "checksum_errors": _parse_int(node.get("checksum_errors")),
            }
        )
    return leaves


def format_prometheus_metrics(
    status_data: dict[str, Any],
    now_epoch: float,
    datasets: list[dict[str, str]] | None = None,
    expected_mounted: list[str] | None = None,
) -> str:
    """Render ZFS vdev error, scrub, encryption key, and mount metrics in Prometheus text format."""
    pools = status_data.get("pools") or {}
    pool_names = sorted(pools) if isinstance(pools, dict) else []

    pool_error_lines: list[str] = []
    vdev_error_lines: list[str] = []
    vdev_state_lines: list[str] = []
    scrub_in_progress_lines: list[str] = []
    scrub_error_lines: list[str] = []
    scrub_end_lines: list[str] = []
    key_loaded_lines: list[str] = []
    dataset_mounted_lines: list[str] = []

    for pool_name in pool_names:
        pool_obj = pools.get(pool_name)
        if not isinstance(pool_obj, dict):
            continue
        esc_pool = escape_label_value(str(pool_obj.get("name", pool_name)))

        pool_error_lines.append(
            f'zfs_pool_error_count{{pool="{esc_pool}"}} {_parse_int(pool_obj.get("error_count"))}'
        )

        vdevs_map = pool_obj.get("vdevs")
        if isinstance(vdevs_map, dict):
            leaves = sorted(
                extract_leaf_vdevs(vdevs_map),
                key=lambda item: (item["name"], item["vdev_type"]),
            )
            for leaf in leaves:
                esc_vdev = escape_label_value(leaf["name"])
                esc_type = escape_label_value(leaf["vdev_type"])
                esc_state = escape_label_value(leaf["state"])
                for err_type, key in (
                    ("read", "read_errors"),
                    ("write", "write_errors"),
                    ("checksum", "checksum_errors"),
                ):
                    vdev_error_lines.append(
                        f'zfs_vdev_errors{{pool="{esc_pool}",vdev="{esc_vdev}",'
                        f'vdev_type="{esc_type}",error_type="{err_type}"}} {leaf[key]}'
                    )
                vdev_state_lines.append(
                    f'zfs_vdev_state{{pool="{esc_pool}",vdev="{esc_vdev}",'
                    f'vdev_type="{esc_type}",state="{esc_state}"}} 1'
                )

        scan_stats = pool_obj.get("scan_stats") or {}
        if isinstance(scan_stats, dict):
            func = str(scan_stats.get("function", "")).lower()
            state = str(scan_stats.get("state", "")).upper()
            in_progress = 1 if (func == "scrub" and state == "SCANNING") else 0
            scrub_in_progress_lines.append(
                f'zfs_pool_scrub_in_progress{{pool="{esc_pool}"}} {in_progress}'
            )
            if func == "scrub":
                scrub_error_lines.append(
                    f'zfs_pool_scrub_errors{{pool="{esc_pool}"}} {_parse_int(scan_stats.get("errors"))}'
                )
                end_time = _parse_int(scan_stats.get("end_time"))
                if end_time > 0:
                    scrub_end_lines.append(
                        f'zfs_pool_scrub_end_timestamp_seconds{{pool="{esc_pool}"}} {end_time}'
                    )
        else:
            scrub_in_progress_lines.append(
                f'zfs_pool_scrub_in_progress{{pool="{esc_pool}"}} 0'
            )

    ds_list = datasets or []
    mounted_by_name = {d["name"]: d.get("mounted", "") for d in ds_list if "name" in d}

    for ds in sorted(ds_list, key=lambda item: item.get("name", "")):
        name = ds.get("name", "")
        if not name:
            continue
        encryption = ds.get("encryption", "")
        keylocation = ds.get("keylocation", "")
        keystatus = ds.get("keystatus", "")
        if (
            encryption not in ("", "off", "-")
            and keylocation not in ("", "none", "-")
            and keystatus in ("available", "unavailable")
        ):
            pool = ds.get("pool") or name.split("/", 1)[0]
            esc_pool = escape_label_value(pool)
            esc_ds = escape_label_value(name)
            loaded = 1 if keystatus == "available" else 0
            key_loaded_lines.append(
                f'zfs_dataset_key_loaded{{pool="{esc_pool}",dataset="{esc_ds}"}} {loaded}'
            )

    for ds_name in sorted(set(expected_mounted or [])):
        if not ds_name:
            continue
        pool = ds_name.split("/", 1)[0]
        esc_pool = escape_label_value(pool)
        esc_ds = escape_label_value(ds_name)
        is_mounted = 1 if mounted_by_name.get(ds_name) == "yes" else 0
        dataset_mounted_lines.append(
            f'zfs_dataset_mounted{{pool="{esc_pool}",dataset="{esc_ds}"}} {is_mounted}'
        )

    lines = [
        "# HELP zfs_pool_error_count Number of known data errors reported by zpool status for the pool.",
        "# TYPE zfs_pool_error_count gauge",
        *pool_error_lines,
        "# HELP zfs_vdev_errors Cumulative read, write, or checksum error count reported for a leaf ZFS vdev.",
        "# TYPE zfs_vdev_errors gauge",
        *vdev_error_lines,
        "# HELP zfs_vdev_state Current state of a leaf ZFS vdev (1 indicates the active state label).",
        "# TYPE zfs_vdev_state gauge",
        *vdev_state_lines,
        "# HELP zfs_pool_scrub_in_progress Whether a ZFS scrub is currently scanning on the pool (1 = scanning, 0 = idle).",
        "# TYPE zfs_pool_scrub_in_progress gauge",
        *scrub_in_progress_lines,
        "# HELP zfs_pool_scrub_errors Number of errors reported by the most recent ZFS scrub.",
        "# TYPE zfs_pool_scrub_errors gauge",
        *scrub_error_lines,
        "# HELP zfs_pool_scrub_end_timestamp_seconds Unix timestamp when the most recent completed ZFS scrub finished.",
        "# TYPE zfs_pool_scrub_end_timestamp_seconds gauge",
        *scrub_end_lines,
        "# HELP zfs_dataset_key_loaded Whether an encrypted ZFS encryption-root dataset key is loaded (1 = available, 0 = unavailable).",
        "# TYPE zfs_dataset_key_loaded gauge",
        *key_loaded_lines,
        "# HELP zfs_dataset_mounted Whether a declared ZFS filesystem dataset is currently mounted (1 = yes, 0 = no).",
        "# TYPE zfs_dataset_mounted gauge",
        *dataset_mounted_lines,
        "# HELP zfs_status_last_scrape_timestamp_seconds Unix timestamp of the last successful ZFS status collection.",
        "# TYPE zfs_status_last_scrape_timestamp_seconds gauge",
        f"zfs_status_last_scrape_timestamp_seconds {int(now_epoch)}",
    ]
    return "\n".join(lines) + "\n"


def collect_zpool_status(zpool_bin: str) -> dict[str, Any]:
    """Query `zpool status -j --json-int` and parse the JSON output."""
    proc = subprocess.run(
        [zpool_bin, "status", "-j", "--json-int"],
        check=True,
        capture_output=True,
        text=True,
    )
    data: Any = json.loads(proc.stdout)
    if not isinstance(data, dict):
        raise TypeError("unexpected zpool status JSON root type")
    return data


def collect_zfs_datasets(zfs_bin: str) -> list[dict[str, str]]:
    """Query `zfs list` for filesystem encryption key and mount status."""
    proc = subprocess.run(
        [
            zfs_bin,
            "list",
            "-Ho",
            "name,encryption,keystatus,keylocation,mounted",
            "-t",
            "filesystem",
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    datasets: list[dict[str, str]] = []
    for line in proc.stdout.splitlines():
        if not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) != 5:
            continue
        name, encryption, keystatus, keylocation, mounted = parts
        datasets.append(
            {
                "name": name,
                "pool": name.split("/", 1)[0],
                "encryption": encryption,
                "keystatus": keystatus,
                "keylocation": keylocation,
                "mounted": mounted,
            }
        )
    return datasets


def write_atomic(path: Path, content: str, mode: int | None = None) -> None:
    """Atomically write content to path using a same-directory temp file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.parent / f".{path.name}.tmp"
    with open(tmp_path, "w", encoding="utf-8") as fh:
        fh.write(content)
        fh.flush()
        os.fsync(fh.fileno())
    if mode is not None:
        os.chmod(tmp_path, mode)
    os.replace(tmp_path, path)


def run_once(
    zpool_bin: str,
    output_path: Path,
    zfs_bin: str = "zfs",
    expected_mounted: list[str] | None = None,
) -> None:
    """Collect current ZFS status and atomically write Prometheus metrics."""
    status_data = collect_zpool_status(zpool_bin)
    datasets = collect_zfs_datasets(zfs_bin)
    metrics_text = format_prometheus_metrics(
        status_data,
        time.time(),
        datasets=datasets,
        expected_mounted=expected_mounted,
    )
    write_atomic(output_path, metrics_text, mode=0o644)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Export ZFS vdev error, scrub, encryption key, and mount metrics to Prometheus textfile collector."
    )
    parser.add_argument(
        "--output", required=True, type=Path, help="Output .prom file path."
    )
    parser.add_argument(
        "--interval",
        type=float,
        default=60.0,
        help="Polling interval in seconds (default: 60.0).",
    )
    parser.add_argument(
        "--zpool",
        default="zpool",
        help="Path to zpool binary (default: zpool).",
    )
    parser.add_argument(
        "--zfs",
        default="zfs",
        help="Path to zfs binary (default: zfs).",
    )
    parser.add_argument(
        "--expected-mounted",
        action="append",
        default=[],
        help="ZFS filesystem dataset expected to be mounted (repeatable).",
    )
    parser.add_argument(
        "--once",
        action="store_true",
        help="Collect once and exit.",
    )
    args = parser.parse_args(argv)

    stop_event = threading.Event()

    def _handle_signal(_signum: int, _frame: Any) -> None:
        stop_event.set()

    signal.signal(signal.SIGTERM, _handle_signal)
    signal.signal(signal.SIGINT, _handle_signal)

    if args.once:
        run_once(args.zpool, args.output, args.zfs, args.expected_mounted)
        return 0

    while not stop_event.is_set():
        try:
            run_once(args.zpool, args.output, args.zfs, args.expected_mounted)
        except Exception as exc:  # noqa: BLE001
            print(
                f"zfs-status: collection failed: {exc}",
                file=sys.stderr,
                flush=True,
            )
        stop_event.wait(args.interval)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
