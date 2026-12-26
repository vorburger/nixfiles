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
import math
import os
import re
import shlex
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any

SHOW_PROPERTIES = (
    "Id,LoadState,ActiveState,SubState,Result,InvocationID,Job,"
    "WantedBy,Requires,BindsTo,Requisite,"
    "ConditionTimestamp,ConditionTimestampMonotonic,"
    "ExecMainStartTimestamp,ExecMainStartTimestampMonotonic,"
    "ExecMainExitTimestampMonotonic,"
    "InactiveEnterTimestampMonotonic,"
    "StateChangeTimestamp,StateChangeTimestampMonotonic"
)

TIMER_SHOW_PROPERTIES = (
    "Id,LoadState,ActiveState,SubState,Unit,"
    "LastTriggerUSec,LastTriggerUSecMonotonic,"
    "NextElapseUSecRealtime,NextElapseUSecMonotonic"
)

BOOT_TARGETS = ("multi-user.target", "graphical.target")
TIMER_TRIGGER_TOLERANCE_SECONDS = 5

_TIMESPAN_TOKEN_RE = re.compile(
    r"(\d+(?:\.\d+)?)\s*(months?|years?|weeks?|days?|hours?|min|msec|ms|usec|us|µs|sec|s|y|w|d|h|m)\b",
    re.IGNORECASE,
)

_TIMESPAN_UNIT_SECONDS = {
    "y": 365.25 * 86400,
    "year": 365.25 * 86400,
    "years": 365.25 * 86400,
    "month": 30.4375 * 86400,
    "months": 30.4375 * 86400,
    "w": 7 * 86400,
    "week": 7 * 86400,
    "weeks": 7 * 86400,
    "d": 86400,
    "day": 86400,
    "days": 86400,
    "h": 3600,
    "hour": 3600,
    "hours": 3600,
    "min": 60,
    "m": 60,
    "s": 1.0,
    "sec": 1.0,
    "ms": 1e-3,
    "msec": 1e-3,
    "us": 1e-6,
    "usec": 1e-6,
    "µs": 1e-6,
}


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


def parse_monotonic_timespan_seconds(value: str | None) -> float:
    """Parse systemd NextElapseUSecMonotonic (format_timespan text or raw µs integer) into seconds."""
    if not value:
        return 0.0
    text = value.strip()
    if not text or text.lower() in ("0", "n/a", "infinity"):
        return 0.0
    if text.isdigit():
        return int(text) / 1_000_000.0
    total = 0.0
    matched = False
    for match in _TIMESPAN_TOKEN_RE.finditer(text):
        matched = True
        amount = float(match.group(1))
        unit = match.group(2).lower()
        total += amount * _TIMESPAN_UNIT_SECONDS[unit]
    if not matched or total <= 0:
        return 0.0
    return total


def is_service_running(svc: dict[str, str] | None) -> bool:
    """Return True iff the systemd service unit is actively executing right now.

    Distinguishes active/running daemons and activating/deactivating oneshots
    from RemainAfterExit=yes services sitting idle in active/exited (e.g. power.service).
    """
    if not svc:
        return False
    active = svc.get("ActiveState", "")
    sub = svc.get("SubState", "")
    return active in ("activating", "deactivating", "reloading") or (
        active == "active" and sub == "running"
    )


def build_timer_metrics(
    timers: list[dict[str, str]],
    services: list[dict[str, str]],
    failed_units: dict[str, dict[str, str]],
    prev_durations: dict[str, float] | None = None,
    now_epoch: float | None = None,
    now_monotonic: float | None = None,
) -> list[dict[str, Any]]:
    """Correlate loaded timer units with their target services and persistent failure state."""
    service_by_id = {u.get("Id", ""): u for u in services if u.get("Id")}
    mono = time.monotonic() if now_monotonic is None else now_monotonic
    results: list[dict[str, Any]] = []

    for timer in timers:
        timer_id = timer.get("Id", "")
        if not timer_id or timer.get("LoadState") != "loaded":
            continue
        unit = timer.get("Unit", "").strip()
        if not unit:
            unit = timer_id.removesuffix(".timer") + ".service"

        last_trigger = parse_unix_timestamp(timer.get("LastTriggerUSec"))
        realtime_next = parse_unix_timestamp(timer.get("NextElapseUSecRealtime"))
        mono_sec = parse_monotonic_timespan_seconds(
            timer.get("NextElapseUSecMonotonic")
        )
        if mono_sec > 0:
            epoch = time.time() if now_epoch is None else now_epoch
            mono_next = max(0, int(epoch - mono + mono_sec))
        else:
            mono_next = 0
        candidates = [ts for ts in (realtime_next, mono_next) if ts > 0]
        next_elapse = min(candidates) if candidates else 0

        duration: float | None = None
        running_duration: float | None = None
        svc = service_by_id.get(unit)
        running = is_service_running(svc)
        if svc:
            start_mono = _parse_int(svc.get("ExecMainStartTimestampMonotonic"))
            exit_mono = _parse_int(svc.get("ExecMainExitTimestampMonotonic"))
            if start_mono > 0 and exit_mono > 0 and exit_mono >= start_mono:
                duration = (exit_mono - start_mono) / 1_000_000.0
            if running:
                state_chg_mono = _parse_int(svc.get("StateChangeTimestampMonotonic"))
                if svc.get("ActiveState") == "activating":
                    run_start_mono = max(start_mono, state_chg_mono)
                else:
                    run_start_mono = start_mono if start_mono > 0 else state_chg_mono
                if run_start_mono > 0:
                    running_duration = max(0.0, mono - (run_start_mono / 1_000_000.0))
        if duration is None and prev_durations and unit in prev_durations:
            duration = prev_durations[unit]

        active_state = timer.get("ActiveState", "")
        if running:
            healthy = 4 if unit in failed_units else 3
        elif unit in failed_units or active_state == "failed":
            healthy = 0
        elif active_state == "active":
            healthy = 1
        else:
            healthy = 2

        results.append(
            {
                "timer": timer_id,
                "unit": unit,
                "last_trigger": last_trigger,
                "next_elapse": next_elapse,
                "duration": duration,
                "running_duration": running_duration,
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
                "# HELP systemd_timer_unit_healthy Whether a systemd timer and its target service are healthy (0 = failed, 1 = healthy, 2 = inactive, 3 = running, 4 = retrying after failure).",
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

        running_timers = [t for t in timers if t.get("running_duration") is not None]
        if running_timers:
            lines.extend(
                [
                    "# HELP systemd_timer_running_duration_seconds Elapsed execution time in seconds for a currently running timer target service.",
                    "# TYPE systemd_timer_running_duration_seconds gauge",
                ]
            )
            for t in running_timers:
                timer_lbl = escape_label_value(t["timer"])
                unit_lbl = escape_label_value(t["unit"])
                lines.append(
                    f'systemd_timer_running_duration_seconds{{timer="{timer_lbl}",unit="{unit_lbl}"}} {float(t["running_duration"]):.3f}'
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


def parse_unit_list(value: str | None) -> list[str]:
    """Parse a whitespace-separated systemd unit list, respecting quoted names."""
    if not value:
        return []
    text = value.strip()
    if not text:
        return []
    try:
        return shlex.split(text)
    except ValueError:
        return text.split()


def detect_dependency_skipped_timer_units(
    timers: list[dict[str, str]],
    services: list[dict[str, str]],
) -> dict[str, dict[str, str]]:
    """Detect active timers whose latest trigger this boot never ran their target service."""
    service_by_id = {u.get("Id", ""): u for u in services if u.get("Id")}
    skipped: dict[str, dict[str, str]] = {}

    for timer in timers:
        timer_id = timer.get("Id", "")
        if (
            not timer_id
            or timer.get("LoadState") != "loaded"
            or timer.get("ActiveState") != "active"
        ):
            continue
        last_trigger = parse_unix_timestamp(timer.get("LastTriggerUSec"))
        last_trigger_mono = parse_monotonic_timespan_seconds(
            timer.get("LastTriggerUSecMonotonic")
        )
        if last_trigger <= 0 or last_trigger_mono <= 0:
            continue

        unit = timer.get("Unit", "").strip()
        if not unit:
            unit = timer_id.removesuffix(".timer") + ".service"

        svc = service_by_id.get(unit)
        if not svc or svc.get("LoadState") != "loaded":
            continue
        if svc.get("ActiveState") != "inactive" or svc.get("Job", "").strip():
            continue

        last_activity = max(
            parse_unix_timestamp(svc.get("ConditionTimestamp")),
            parse_unix_timestamp(svc.get("ExecMainStartTimestamp")),
            parse_unix_timestamp(svc.get("StateChangeTimestamp")),
        )
        if last_activity < last_trigger - TIMER_TRIGGER_TOLERANCE_SECONDS:
            skipped[unit] = {"invocation_id": f"timer-dependency-skip:{last_trigger}"}

    return skipped


def find_boot_dependency_skip_candidates(
    units: list[dict[str, str]],
    timer_target_units: set[str],
) -> list[dict[str, str]]:
    """Return enabled boot services that never started and have hard dependencies."""
    boot_targets = set(BOOT_TARGETS)
    candidates: list[dict[str, str]] = []

    for u in units:
        name = u.get("Id", "")
        if not name or name in timer_target_units or u.get("LoadState") != "loaded":
            continue
        if u.get("ActiveState") != "inactive" or u.get("Job", "").strip():
            continue
        if (
            _parse_int(u.get("ConditionTimestampMonotonic")) != 0
            or _parse_int(u.get("ExecMainStartTimestampMonotonic")) != 0
            or _parse_int(u.get("InactiveEnterTimestampMonotonic")) != 0
        ):
            continue
        if not (set(parse_unit_list(u.get("WantedBy"))) & boot_targets):
            continue
        hard_deps = (
            set(parse_unit_list(u.get("Requires")))
            | set(parse_unit_list(u.get("BindsTo")))
            | set(parse_unit_list(u.get("Requisite")))
        )
        if hard_deps:
            candidates.append(u)

    return candidates


def detect_dependency_skipped_boot_units(
    units: list[dict[str, str]],
    unit_active_states: dict[str, str],
    timer_target_units: set[str],
) -> dict[str, dict[str, str]]:
    """Detect enabled boot services skipped because a hard dependency is not active."""
    active_boot_targets = {
        t for t in BOOT_TARGETS if unit_active_states.get(t) == "active"
    }
    if not active_boot_targets:
        return {}

    skipped: dict[str, dict[str, str]] = {}
    for u in find_boot_dependency_skip_candidates(units, timer_target_units):
        if not (set(parse_unit_list(u.get("WantedBy"))) & active_boot_targets):
            continue
        hard_deps = (
            set(parse_unit_list(u.get("Requires")))
            | set(parse_unit_list(u.get("BindsTo")))
            | set(parse_unit_list(u.get("Requisite")))
        )
        if any(
            unit_active_states.get(dep) not in ("active", "reloading")
            for dep in hard_deps
        ):
            skipped[u["Id"]] = {"invocation_id": "boot-dependency-skip"}

    return skipped


def collect_unit_active_states(
    systemctl_bin: str,
    unit_names: list[str],
) -> dict[str, str]:
    """Query ActiveState for a set of systemd units (targets, mounts, services, etc.)."""
    unique_names = sorted({n for n in unit_names if n})
    if not unique_names:
        return {}
    show_proc = subprocess.run(
        [
            systemctl_bin,
            "show",
            "--property=Id,ActiveState",
            "--",
            *unique_names,
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    parsed = parse_systemctl_show(show_proc.stdout)
    return {u["Id"]: u.get("ActiveState", "") for u in parsed if u.get("Id")}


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
            "--timestamp=unix",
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


def _parse_failed_units_map(raw_map: Any) -> dict[str, dict[str, str]]:
    if not isinstance(raw_map, dict):
        return {}
    state: dict[str, dict[str, str]] = {}
    for key, val in raw_map.items():
        if isinstance(key, str) and isinstance(val, dict):
            inv_id = val.get("invocation_id", "")
            if isinstance(inv_id, str):
                state[key] = {"invocation_id": inv_id}
    return state


def load_state(state_path: Path) -> tuple[dict[str, dict[str, str]], dict[str, float]]:
    """Load persisted failed unit and timer duration state from JSON (v2 or legacy v1)."""
    try:
        raw: Any = json.loads(state_path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}, {}
    except (OSError, json.JSONDecodeError) as exc:
        print(
            f"systemd-unit-health: ignoring unreadable state {state_path}: {exc}",
            file=sys.stderr,
        )
        return {}, {}

    if not isinstance(raw, dict):
        return {}, {}

    if "failed_units" in raw and isinstance(raw["failed_units"], dict):
        failed = _parse_failed_units_map(raw["failed_units"])
        durations: dict[str, float] = {}
        raw_durations = raw.get("last_durations")
        if isinstance(raw_durations, dict):
            for key, val in raw_durations.items():
                if (
                    isinstance(key, str)
                    and isinstance(val, (int, float))
                    and not isinstance(val, bool)
                    and math.isfinite(val)
                    and val >= 0
                ):
                    durations[key] = float(val)
        return failed, durations

    return _parse_failed_units_map(raw), {}


def run_once(
    systemctl_bin: str,
    output_path: Path,
    state_path: Path,
    prev_failed: dict[str, dict[str, str]],
    prev_durations: dict[str, float] | None = None,
) -> tuple[dict[str, dict[str, str]], dict[str, float]]:
    """Collect current systemd state, update tracker, and atomically write outputs."""
    units = collect_units(systemctl_bin)
    raw_timers = collect_timers(systemctl_bin)
    next_failed = update_failed_units(units, prev_failed)
    timer_dep_skipped = detect_dependency_skipped_timer_units(raw_timers, units)
    timer_target_units = {
        (
            t.get("Unit", "").strip()
            or (t.get("Id", "").removesuffix(".timer") + ".service")
        )
        for t in raw_timers
        if t.get("Id") and t.get("LoadState") == "loaded"
    }
    boot_candidates = find_boot_dependency_skip_candidates(units, timer_target_units)
    if boot_candidates:
        dep_names = list(BOOT_TARGETS)
        for u in boot_candidates:
            dep_names.extend(parse_unit_list(u.get("Requires")))
            dep_names.extend(parse_unit_list(u.get("BindsTo")))
            dep_names.extend(parse_unit_list(u.get("Requisite")))
        unit_active_states = collect_unit_active_states(systemctl_bin, dep_names)
        boot_dep_skipped = detect_dependency_skipped_boot_units(
            units, unit_active_states, timer_target_units
        )
    else:
        boot_dep_skipped = {}
    effective_failed = {**boot_dep_skipped, **timer_dep_skipped, **next_failed}
    now = time.time()
    now_mono = time.monotonic()
    timer_metrics = build_timer_metrics(
        raw_timers,
        units,
        effective_failed,
        prev_durations=prev_durations,
        now_epoch=now,
        now_monotonic=now_mono,
    )
    next_durations = {
        t["unit"]: float(t["duration"])
        for t in timer_metrics
        if t.get("duration") is not None
    }
    metrics_text = format_prometheus_metrics(
        effective_failed, now, timers=timer_metrics
    )
    state_payload = {
        "version": 2,
        "failed_units": next_failed,
        "last_durations": next_durations,
    }
    write_atomic(state_path, json.dumps(state_payload, sort_keys=True) + "\n")
    write_atomic(output_path, metrics_text, mode=0o644)
    return next_failed, next_durations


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

    prev_failed, prev_durations = load_state(args.state)

    if args.once:
        run_once(args.systemctl, args.output, args.state, prev_failed, prev_durations)
        return 0

    while not stop_event.is_set():
        try:
            prev_failed, prev_durations = run_once(
                args.systemctl, args.output, args.state, prev_failed, prev_durations
            )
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
