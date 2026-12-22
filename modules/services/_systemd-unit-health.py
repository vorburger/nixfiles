#!/usr/bin/env python3
"""Export persistent systemd service failure metrics for Prometheus textfile collector.

NixOS switch-to-configuration calls systemd.reset_failed(), which resets failed
oneshot/timer services from ActiveState=failed back to ActiveState=inactive while
preserving InvocationID and updating StateChangeTimestampMonotonic without changing
InactiveEnterTimestampMonotonic. This collector tracks failed service invocations
across reset_failed() and long timer reruns until they genuinely succeed or are
unloaded/removed.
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

SHOW_PROPERTIES = (
    "Id,LoadState,ActiveState,SubState,Result,InvocationID,"
    "InactiveEnterTimestampMonotonic,StateChangeTimestampMonotonic,"
    "ExecMainStartTimestampMonotonic,ExecMainExitTimestampMonotonic"
)

TIMER_SHOW_PROPERTIES = (
    "Id,LoadState,ActiveState,SubState,Unit,LastTriggerUSec,NextElapseUSecRealtime"
)


def parse_systemctl_show(output: str) -> list[dict[str, str]]:
    """Parse multi-unit output from `systemctl show` into a list of dicts."""
    units: list[dict[str, str]] = []
    for block in output.strip().split("\n\n"):
        if not block.strip():
            continue
        unit: dict[str, str] = {}
        for line in block.splitlines():
            if "=" not in line:
                continue
            key, value = line.split("=", 1)
            unit[key] = value
        if unit:
            units.append(unit)
    return units


def _parse_int(value: str | None) -> int:
    if not value:
        return 0
    try:
        return int(value)
    except ValueError:
        return 0


def parse_unix_timestamp(value: str | None) -> int:
    """Parse systemd `--timestamp=unix` values (`@<epoch>`, `<epoch>`, `n/a`, empty) into integer seconds."""
    if not value:
        return 0
    text = value.strip()
    if not text or text == "n/a":
        return 0
    text = text.removeprefix("@")
    try:
        ts = int(float(text))
    except ValueError:
        return 0
    return max(0, ts)


def build_timer_metrics(
    timers: list[dict[str, str]],
    services: list[dict[str, str]],
    failed_units: dict[str, dict[str, str]],
) -> list[dict[str, Any]]:
    """Correlate loaded timer units with their target services and persistent failure state."""
    service_by_id = {u.get("Id", ""): u for u in services if u.get("Id")}
    results: list[dict[str, Any]] = []

    for timer in timers:
        timer_id = timer.get("Id", "")
        if not timer_id or timer.get("LoadState") != "loaded":
            continue
        unit = timer.get("Unit", "").strip()
        if not unit:
            unit = timer_id.removesuffix(".timer") + ".service"

        last_trigger = parse_unix_timestamp(timer.get("LastTriggerUSec"))
        next_elapse = parse_unix_timestamp(timer.get("NextElapseUSecRealtime"))

        duration: float | None = None
        svc = service_by_id.get(unit)
        if svc:
            start_mono = _parse_int(svc.get("ExecMainStartTimestampMonotonic"))
            exit_mono = _parse_int(svc.get("ExecMainExitTimestampMonotonic"))
            if start_mono > 0 and exit_mono > 0 and exit_mono >= start_mono:
                duration = (exit_mono - start_mono) / 1_000_000.0

        healthy = (
            0 if (unit in failed_units or timer.get("ActiveState") == "failed") else 1
        )
        results.append(
            {
                "timer": timer_id,
                "unit": unit,
                "last_trigger": last_trigger,
                "next_elapse": next_elapse,
                "duration": duration,
                "healthy": healthy,
            }
        )

    results.sort(key=lambda item: item["timer"])
    return results


def update_failed_units(
    units: list[dict[str, str]],
    prev_failed: dict[str, dict[str, str]],
) -> dict[str, dict[str, str]]:
    """Compute the next set of persistently failed systemd service units."""
    next_failed: dict[str, dict[str, str]] = {}

    for u in units:
        name = u.get("Id", "")
        if not name or u.get("LoadState") != "loaded":
            continue

        active = u.get("ActiveState", "")
        inv_id = u.get("InvocationID", "")
        inact_mono = _parse_int(u.get("InactiveEnterTimestampMonotonic"))
        chg_mono = _parse_int(u.get("StateChangeTimestampMonotonic"))

        if active == "failed":
            next_failed[name] = {"invocation_id": inv_id}
        elif active == "active":
            continue
        elif active in ("activating", "deactivating", "reloading"):
            if name in prev_failed:
                next_failed[name] = dict(prev_failed[name])
        elif active == "inactive":
            if (
                name in prev_failed
                and inv_id
                and inv_id == prev_failed[name].get("invocation_id")
            ):
                next_failed[name] = dict(prev_failed[name])
            elif inact_mono > 0 and chg_mono > inact_mono:
                next_failed[name] = {"invocation_id": inv_id}
        else:
            if name in prev_failed:
                next_failed[name] = dict(prev_failed[name])

    return next_failed


def escape_label_value(val: str) -> str:
    """Escape a value for Prometheus text exposition label format."""
    return val.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def format_prometheus_metrics(
    failed_units: dict[str, dict[str, str]],
    now_epoch: float,
    timers: list[dict[str, Any]] | None = None,
) -> str:
    """Render persistent failed systemd unit and timer metrics in Prometheus text format."""
    lines = [
        "# HELP systemd_unit_failed Whether a systemd service unit is in a persistently failed state (survives reset-failed and reruns until it succeeds or is unloaded).",
        "# TYPE systemd_unit_failed gauge",
    ]
    for name in sorted(failed_units):
        escaped = escape_label_value(name)
        lines.append(f'systemd_unit_failed{{name="{escaped}"}} 1')

    if timers:
        lines.extend(
            [
                "# HELP systemd_timer_unit_healthy Whether a systemd timer and its target service are healthy (1 = healthy, 0 = failed).",
                "# TYPE systemd_timer_unit_healthy gauge",
            ]
        )
        for t in timers:
            timer_lbl = escape_label_value(t["timer"])
            unit_lbl = escape_label_value(t["unit"])
            lines.append(
                f'systemd_timer_unit_healthy{{timer="{timer_lbl}",unit="{unit_lbl}"}} {int(t["healthy"])}'
            )

        lines.extend(
            [
                "# HELP systemd_timer_last_trigger_timestamp_seconds Unix timestamp of the last time a systemd timer triggered (0 if never).",
                "# TYPE systemd_timer_last_trigger_timestamp_seconds gauge",
            ]
        )
        for t in timers:
            timer_lbl = escape_label_value(t["timer"])
            unit_lbl = escape_label_value(t["unit"])
            lines.append(
                f'systemd_timer_last_trigger_timestamp_seconds{{timer="{timer_lbl}",unit="{unit_lbl}"}} {int(t["last_trigger"])}'
            )

        lines.extend(
            [
                "# HELP systemd_timer_next_elapse_timestamp_seconds Unix timestamp of the next scheduled elapse of a systemd timer (0 if unscheduled).",
                "# TYPE systemd_timer_next_elapse_timestamp_seconds gauge",
            ]
        )
        for t in timers:
            timer_lbl = escape_label_value(t["timer"])
            unit_lbl = escape_label_value(t["unit"])
            lines.append(
                f'systemd_timer_next_elapse_timestamp_seconds{{timer="{timer_lbl}",unit="{unit_lbl}"}} {int(t["next_elapse"])}'
            )

        duration_timers = [t for t in timers if t.get("duration") is not None]
        if duration_timers:
            lines.extend(
                [
                    "# HELP systemd_timer_last_duration_seconds Duration in seconds of the last completed execution of a timer's target service.",
                    "# TYPE systemd_timer_last_duration_seconds gauge",
                ]
            )
            for t in duration_timers:
                timer_lbl = escape_label_value(t["timer"])
                unit_lbl = escape_label_value(t["unit"])
                lines.append(
                    f'systemd_timer_last_duration_seconds{{timer="{timer_lbl}",unit="{unit_lbl}"}} {float(t["duration"]):.3f}'
                )

    lines.extend(
        [
            "# HELP systemd_unit_failed_count Number of systemd service units in a persistently failed state.",
            "# TYPE systemd_unit_failed_count gauge",
            f"systemd_unit_failed_count {len(failed_units)}",
            "# HELP systemd_unit_health_last_scrape_timestamp_seconds Unix timestamp of the last successful systemd unit health collection.",
            "# TYPE systemd_unit_health_last_scrape_timestamp_seconds gauge",
            f"systemd_unit_health_last_scrape_timestamp_seconds {int(now_epoch)}",
        ]
    )
    return "\n".join(lines) + "\n"


def collect_units(systemctl_bin: str) -> list[dict[str, str]]:
    """Query systemd for all loaded/listed service units and their properties."""
    list_proc = subprocess.run(
        [
            systemctl_bin,
            "list-units",
            "--all",
            "--type=service",
            "--no-legend",
            "--plain",
            "--full",
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    names = []
    for line in list_proc.stdout.splitlines():
        parts = line.split()
        if parts and parts[0].endswith(".service"):
            names.append(parts[0])
    if not names:
        return []

    show_proc = subprocess.run(
        [
            systemctl_bin,
            "show",
            f"--property={SHOW_PROPERTIES}",
            "--",
            *names,
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    return parse_systemctl_show(show_proc.stdout)


def collect_timers(systemctl_bin: str) -> list[dict[str, str]]:
    """Query systemd for all loaded/listed timer units and their schedule properties."""
    list_proc = subprocess.run(
        [
            systemctl_bin,
            "list-units",
            "--all",
            "--type=timer",
            "--no-legend",
            "--plain",
            "--full",
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    names = []
    for line in list_proc.stdout.splitlines():
        parts = line.split()
        if parts and parts[0].endswith(".timer"):
            names.append(parts[0])
    if not names:
        return []

    show_proc = subprocess.run(
        [
            systemctl_bin,
            "show",
            "--timestamp=unix",
            f"--property={TIMER_SHOW_PROPERTIES}",
            "--",
            *names,
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    return parse_systemctl_show(show_proc.stdout)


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


def load_state(state_path: Path) -> dict[str, dict[str, str]]:
    """Load persisted failed unit state from JSON, returning {} if missing/corrupt."""
    try:
        raw: Any = json.loads(state_path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    except (OSError, json.JSONDecodeError) as exc:
        print(
            f"systemd-unit-health: ignoring unreadable state {state_path}: {exc}",
            file=sys.stderr,
        )
        return {}

    if not isinstance(raw, dict):
        return {}
    state: dict[str, dict[str, str]] = {}
    for key, val in raw.items():
        if isinstance(key, str) and isinstance(val, dict):
            inv_id = val.get("invocation_id", "")
            if isinstance(inv_id, str):
                state[key] = {"invocation_id": inv_id}
    return state


def run_once(
    systemctl_bin: str,
    output_path: Path,
    state_path: Path,
    prev_failed: dict[str, dict[str, str]],
) -> dict[str, dict[str, str]]:
    """Collect current systemd state, update tracker, and atomically write outputs."""
    units = collect_units(systemctl_bin)
    raw_timers = collect_timers(systemctl_bin)
    next_failed = update_failed_units(units, prev_failed)
    timer_metrics = build_timer_metrics(raw_timers, units, next_failed)
    now = time.time()
    metrics_text = format_prometheus_metrics(next_failed, now, timers=timer_metrics)
    write_atomic(state_path, json.dumps(next_failed, sort_keys=True) + "\n")
    write_atomic(output_path, metrics_text, mode=0o644)
    return next_failed


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Export persistent systemd service failure metrics to Prometheus textfile collector."
    )
    parser.add_argument(
        "--output", required=True, type=Path, help="Output .prom file path."
    )
    parser.add_argument(
        "--state", required=True, type=Path, help="State JSON file path."
    )
    parser.add_argument(
        "--interval",
        type=float,
        default=15.0,
        help="Polling interval in seconds (default: 15.0).",
    )
    parser.add_argument(
        "--systemctl",
        default="systemctl",
        help="Path to systemctl binary (default: systemctl).",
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

    prev_failed = load_state(args.state)

    if args.once:
        run_once(args.systemctl, args.output, args.state, prev_failed)
        return 0

    while not stop_event.is_set():
        try:
            prev_failed = run_once(args.systemctl, args.output, args.state, prev_failed)
        except Exception as exc:  # noqa: BLE001
            print(
                f"systemd-unit-health: collection failed: {exc}",
                file=sys.stderr,
                flush=True,
            )
        stop_event.wait(args.interval)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
