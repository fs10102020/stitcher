#!/usr/bin/env python3
"""Reference MSIX revision mapping and monotonic upgrade validator."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

SEMVER = re.compile(
    r"^(?P<major>0|[1-9][0-9]*)\.(?P<minor>0|[1-9][0-9]*)\.(?P<patch>0|[1-9][0-9]*)"
    r"(?:-(?P<stage>alpha|beta|rc)(?:\.(?P<sequence>[0-9]+))?)?$"
)
STAGE_BASE = {"alpha": 1, "beta": 10001, "rc": 20001}


def msix_components(version: str) -> tuple[int, int, int, int]:
    match = SEMVER.fullmatch(version)
    if match is None:
        raise ValueError(
            "MSIX release versions must be X.Y.Z, X.Y.Z-alpha[.N], "
            "X.Y.Z-beta[.N], or X.Y.Z-rc[.N]"
        )
    major, minor, patch = (int(match.group(name)) for name in ("major", "minor", "patch"))
    for value in (major, minor, patch):
        if value > 65535:
            raise ValueError("MSIX major/minor/patch components must be <= 65535")
    stage = match.group("stage")
    if stage is None:
        revision = 65535
    else:
        sequence = int(match.group("sequence") or "0")
        if sequence > 9999:
            raise ValueError("MSIX prerelease sequence must be <= 9999")
        revision = STAGE_BASE[stage] + sequence
    return major, minor, patch, revision


def validate_sequence(versions: list[str]) -> list[str]:
    errors: list[str] = []
    previous: tuple[int, int, int, int] | None = None
    for version in versions:
        try:
            current = msix_components(version)
        except ValueError as exc:
            errors.append(f"{version}: {exc}")
            continue
        if previous is not None and current <= previous:
            errors.append(f"MSIX version sequence is not strictly increasing at {version}: {current} <= {previous}")
        previous = current
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version")
    parser.add_argument("--sequence", type=Path)
    parser.add_argument("--print-components", action="store_true")
    args = parser.parse_args(argv)
    if (args.version is None) == (args.sequence is None):
        parser.error("provide exactly one of --version or --sequence")
    try:
        if args.version is not None:
            components = msix_components(args.version)
            if args.print_components:
                print(".".join(str(value) for value in components))
            else:
                print(f"MSIX version {args.version} maps to {'.'.join(str(value) for value in components)}")
            return 0
        raw = json.loads(args.sequence.read_text(encoding="utf-8"))
        if not isinstance(raw, list) or not all(isinstance(item, str) for item in raw):
            raise ValueError("sequence JSON must be an array of version strings")
        errors = validate_sequence(raw)
    except (OSError, ValueError, json.JSONDecodeError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    if errors:
        for error in errors:
            print(f"error: {error}", file=sys.stderr)
        return 1
    print(f"Validated monotonic MSIX sequence: {len(raw)} versions")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
