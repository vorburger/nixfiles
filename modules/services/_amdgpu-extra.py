#!/usr/bin/env python3
"""Export AMDGPU engine busy and ROCm/KFD metrics for Prometheus textfile collector.

Collects per-card memory controller and VCN video engine busy percentages from
`/sys/class/drm/card*/device/` and aggregates active ROCm/KFD VRAM allocations,
process count, and hardware queue count from `/sys/class/kfd/kfd/proc/`.
"""

from __future__ import annotations

import argparse
import os
import re
import signal
import sys
import threading
import time
from pathlib import Path
from typing import Any

DEFAULT_DRM_ROOT = Path("/sys/class/drm")
DEFAULT_KFD_PROC_ROOT = Path("/sys/class/kfd/kfd/proc")
CARD_DIR_RE = re.compile(r"^card[0-9]+$")


def escape_label_value(val: str) -> str:
    """Escape a value for Prometheus text exposition label format."""
    return val.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def _read_int(path: Path) -> int | None:
    try:
        raw = path.read_text(encoding="utf-8").strip()
    except (FileNotFoundError, ProcessLookupError, OSError):
        return None
    if not raw:
        return None
    try:
        return int(raw)
    except ValueError:
        return None


def collect_drm_metrics(drm_root: Path) -> list[dict[str, Any]]:
    """Collect memory and VCN busy percentages for each DRM card directory."""
    if not drm_root.is_dir():
        return []

    try:
        entries = sorted(drm_root.iterdir(), key=lambda p: p.name)
    except OSError:
        return []

    cards: list[dict[str, Any]] = []
    for entry in entries:
        if not CARD_DIR_RE.match(entry.name):
            continue
        device_dir = entry / "device"
        mem_busy = _read_int(device_dir / "mem_busy_percent")
        vcn_busy = _read_int(device_dir / "vcn_busy_percent")
        if mem_busy is None and vcn_busy is None:
            continue
        cards.append(
            {
                "card": entry.name,
                "mem_busy_percent": mem_busy,
                "vcn_busy_percent": vcn_busy,
            }
        )
    return cards


def collect_kfd_metrics(kfd_proc_root: Path) -> dict[str, int]:
    """Aggregate VRAM bytes, process count, and hardware queue count from KFD procfs."""
    vram_total = 0
    proc_count = 0
    queue_count = 0

    if not kfd_proc_root.is_dir():
        return {
            "vram_used_bytes": 0,
            "processes": 0,
            "queues": 0,
        }

    try:
        entries = list(kfd_proc_root.iterdir())
    except OSError:
        return {
            "vram_used_bytes": 0,
            "processes": 0,
            "queues": 0,
        }

    for entry in entries:
        if not entry.name.isdigit():
            continue
        try:
            children = list(entry.iterdir())
        except (FileNotFoundError, ProcessLookupError, OSError):
            continue

        proc_count += 1
        for child in children:
            if child.name.startswith("vram_"):
                val = _read_int(child)
                if val is not None:
                    vram_total += val
            elif child.name == "queues":
                try:
                    queue_count += sum(1 for _ in child.iterdir())
                except (FileNotFoundError, ProcessLookupError, OSError):
                    continue

    return {
        "vram_used_bytes": vram_total,
        "processes": proc_count,
        "queues": queue_count,
    }


def format_prometheus_metrics(
    drm_cards: list[dict[str, Any]],
    kfd_stats: dict[str, int],
    now_epoch: float,
) -> str:
    """Render AMDGPU engine and ROCm/KFD metrics in Prometheus text format."""
    mem_busy_lines: list[str] = []
    vcn_busy_lines: list[str] = []

    for card in sorted(drm_cards, key=lambda item: item["card"]):
        esc_card = escape_label_value(str(card["card"]))
        mem_busy = card.get("mem_busy_percent")
        vcn_busy = card.get("vcn_busy_percent")
        if mem_busy is not None:
            mem_busy_lines.append(
                f'amdgpu_memory_busy_percent{{card="{esc_card}"}} {int(mem_busy)}'
            )
        if vcn_busy is not None:
            vcn_busy_lines.append(
                f'amdgpu_vcn_busy_percent{{card="{esc_card}"}} {int(vcn_busy)}'
            )

    lines = [
        "# HELP amdgpu_memory_busy_percent Percent of time the AMD GPU memory controller is busy.",
        "# TYPE amdgpu_memory_busy_percent gauge",
        *mem_busy_lines,
        "# HELP amdgpu_vcn_busy_percent Percent of time the AMD GPU VCN video engine is busy.",
        "# TYPE amdgpu_vcn_busy_percent gauge",
        *vcn_busy_lines,
        "# HELP amdgpu_kfd_vram_used_bytes Total VRAM bytes allocated by active ROCm/KFD compute processes.",
        "# TYPE amdgpu_kfd_vram_used_bytes gauge",
        f"amdgpu_kfd_vram_used_bytes {int(kfd_stats['vram_used_bytes'])}",
        "# HELP amdgpu_kfd_processes Number of active ROCm/KFD compute processes under /sys/class/kfd/kfd/proc.",
        "# TYPE amdgpu_kfd_processes gauge",
        f"amdgpu_kfd_processes {int(kfd_stats['processes'])}",
        "# HELP amdgpu_kfd_queues Total number of open ROCm/KFD hardware queues across active processes.",
        "# TYPE amdgpu_kfd_queues gauge",
        f"amdgpu_kfd_queues {int(kfd_stats['queues'])}",
        "# HELP amdgpu_extra_last_scrape_timestamp_seconds Unix timestamp of the last successful AMDGPU extra collection.",
        "# TYPE amdgpu_extra_last_scrape_timestamp_seconds gauge",
        f"amdgpu_extra_last_scrape_timestamp_seconds {int(now_epoch)}",
    ]
    return "\n".join(lines) + "\n"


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


def run_once(drm_root: Path, kfd_proc_root: Path, output_path: Path) -> None:
    """Collect current AMDGPU/KFD sysfs metrics and atomically write Prometheus output."""
    drm_cards = collect_drm_metrics(drm_root)
    kfd_stats = collect_kfd_metrics(kfd_proc_root)
    metrics_text = format_prometheus_metrics(drm_cards, kfd_stats, time.time())
    write_atomic(output_path, metrics_text, mode=0o644)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Export AMDGPU engine busy and ROCm/KFD metrics to Prometheus textfile collector."
    )
    parser.add_argument(
        "--output", required=True, type=Path, help="Output .prom file path."
    )
    parser.add_argument(
        "--interval",
        type=float,
        default=15.0,
        help="Polling interval in seconds (default: 15.0).",
    )
    parser.add_argument(
        "--drm-root",
        type=Path,
        default=DEFAULT_DRM_ROOT,
        help=f"DRM sysfs root directory (default: {DEFAULT_DRM_ROOT}).",
    )
    parser.add_argument(
        "--kfd-proc-root",
        type=Path,
        default=DEFAULT_KFD_PROC_ROOT,
        help=f"KFD proc sysfs directory (default: {DEFAULT_KFD_PROC_ROOT}).",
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
        run_once(args.drm_root, args.kfd_proc_root, args.output)
        return 0

    while not stop_event.is_set():
        try:
            run_once(args.drm_root, args.kfd_proc_root, args.output)
        except Exception as exc:  # noqa: BLE001
            print(
                f"amdgpu-extra: collection failed: {exc}",
                file=sys.stderr,
                flush=True,
            )
        stop_event.wait(args.interval)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
