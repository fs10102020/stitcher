#!/usr/bin/env python3
"""Fail a release when its tag and checked-in product versions disagree."""

from __future__ import annotations

import re
import sys
from pathlib import Path


VERSION_PATTERN = re.compile(
    r"(?:0|[1-9][0-9]*)\."
    r"(?:0|[1-9][0-9]*)\."
    r"(?:0|[1-9][0-9]*)"
    r"(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?"
    r"(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?"
)
FLUTTER_VERSION_PATTERN = re.compile(
    r"(?P<name>(?:0|[1-9][0-9]*)\."
    r"(?:0|[1-9][0-9]*)\."
    r"(?:0|[1-9][0-9]*)"
    r"(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?)"
    r"\+(?P<build>[1-9][0-9]*)"
)
MAX_ANDROID_VERSION_CODE = 2_100_000_000


def fail(message: str) -> "NoReturn":
    raise SystemExit(message)


def workspace_version(cargo_toml: str) -> str:
    section = re.search(
        r"(?ms)^\[workspace\.package\]\s*$\n(.*?)(?=^\[|\Z)", cargo_toml
    )
    if section is None:
        fail("Cargo.toml has no [workspace.package] section")
    match = re.search(r'(?m)^version\s*=\s*"([^"]+)"\s*$', section.group(1))
    if match is None:
        fail("Cargo.toml [workspace.package] has no version")
    return match.group(1)


def flutter_version(pubspec: str) -> tuple[str, int]:
    match = re.search(r"(?m)^version:\s*([^\s#]+)\s*(?:#.*)?$", pubspec)
    if match is None:
        fail("apps/stitcher/pubspec.yaml has no version")
    parsed = FLUTTER_VERSION_PATTERN.fullmatch(match.group(1))
    if parsed is None:
        fail(
            "apps/stitcher/pubspec.yaml version must use semantic "
            "version-name+positive-Android-versionCode syntax"
        )
    version_code = int(parsed.group("build"))
    if version_code > MAX_ANDROID_VERSION_CODE:
        fail(
            "apps/stitcher/pubspec.yaml Android versionCode exceeds "
            f"{MAX_ANDROID_VERSION_CODE}"
        )
    return parsed.group("name"), version_code


def main() -> None:
    root = Path(__file__).resolve().parent.parent
    rust = workspace_version((root / "Cargo.toml").read_text(encoding="utf-8"))
    flutter_name, flutter_code = flutter_version(
        (root / "apps/stitcher/pubspec.yaml").read_text(encoding="utf-8")
    )

    # --self-consistent runs on every commit so drift between the Rust
    # workspace and Flutter package is caught before a release tag exists.
    if len(sys.argv) == 2 and sys.argv[1] == "--self-consistent":
        print(
            f"Versions are internally consistent: Rust={rust} "
            f"Flutter={flutter_name} (versionCode {flutter_code})."
        )
        return

    if len(sys.argv) != 2:
        fail("usage: verify_release_version.py VERSION | --self-consistent")

    requested = sys.argv[1]
    if VERSION_PATTERN.fullmatch(requested) is None:
        fail(f"Release version is not valid semantic version syntax: {requested!r}")
    # Cargo retains semantic-version build metadata. Flutter reserves its final
    # +component for Android's monotonically increasing integer versionCode, so
    # Android's versionName corresponds to the requested version without SemVer
    # build metadata.
    requested_flutter_name = requested.split("+", maxsplit=1)[0]
    mismatches = [
        f"Rust workspace={rust}" if rust != requested else "",
        (
            f"Flutter versionName={flutter_name}"
            if flutter_name != requested_flutter_name
            else ""
        ),
    ]
    mismatches = [item for item in mismatches if item]
    if mismatches:
        fail(
            f"Tag version {requested} does not match checked-in versions: "
            + ", ".join(mismatches)
        )

    print(
        f"Release version {requested} matches Rust and Flutter metadata "
        f"(Android versionCode {flutter_code})."
    )


if __name__ == "__main__":
    main()
