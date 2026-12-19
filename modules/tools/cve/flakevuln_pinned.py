"""Run flakevuln scan on the currently pinned flake.lock without re-locking."""

import argparse
import sys
from pathlib import Path

from flakevuln import main as fm


def _parse_args(argv=None):
    parser = argparse.ArgumentParser(
        description="Scan flake targets at the committed flake.lock only (no re-lock)."
    )
    parser.add_argument("-f", "--flakeref", required=True)
    parser.add_argument("-t", "--target", required=True, action="extend", nargs="+")
    parser.add_argument("-w", "--whitelist", type=Path)
    parser.add_argument("--input-name", default="nixpkgs")
    parser.add_argument("--project-name", default="")
    parser.add_argument("--project-url", default="")
    parser.add_argument("--findings", required=True, type=Path)
    parser.add_argument("--sarif", type=Path)
    parser.add_argument("--sarif-location", type=fm._sarif_location)
    parser.add_argument("--strict-scanner", action="store_true")
    parser.add_argument("--verbose", type=int, default=1)
    return parser.parse_args(argv)


def main(argv=None):
    args = _parse_args(argv)
    fm._init_logging(args.verbose)
    targets = fm._deduplicated_targets(args.target)
    if args.sarif is not None and len(targets) != 1:
        fm.LOG.fatal("SARIF output requires exactly one target")
        return 1
    if args.sarif is not None and not args.sarif_location:
        fm.LOG.fatal("SARIF output requires --sarif-location")
        return 1
    if args.sarif is not None:
        args.sarif.resolve().unlink(missing_ok=True)
    fm.exit_unless_command_exists("nix")
    fm.exit_unless_command_exists("vulnxscan")
    scanner = fm.FlakeScanner(
        args.flakeref,
        input_name=args.input_name,
        unstable_ref="",
        project_name=args.project_name,
        project_url=args.project_url,
        verbosity=args.verbose,
        sarif_out=args.sarif,
        sarif_location=args.sarif_location,
        strict_scanner=args.strict_scanner,
    )
    scanner._lock_updated_lockfile = None
    scanner._set_comparison_skipped(
        fm.PIN_LOCK_UPDATED,
        "Skipped upstream comparison: --no-relock requested.",
    )
    whitelist = fm._usable_whitelist_path(args.whitelist)
    for target in targets:
        scanner.scan_target(target, whitelist=whitelist)
    scanner.write_findings(args.findings)
    return 0


if __name__ == "__main__":
    sys.exit(main())
