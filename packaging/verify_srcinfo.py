#!/usr/bin/env python3
"""Validate the release-shaped AUR ``.SRCINFO`` contract."""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path


def parse_srcinfo(source: Path | str) -> dict[str, list[str]]:
    values: dict[str, list[str]] = {}
    if isinstance(source, Path):
        text = source.read_text(encoding="utf-8")
        label = str(source)
    else:
        text = source
        label = "<SRCINFO>"
    for number, raw_line in enumerate(text.splitlines(), 1):
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if " = " not in line:
            raise ValueError(f"{label}:{number}: malformed .SRCINFO line")
        key, value = line.split(" = ", 1)
        if not re.fullmatch(r"[a-z][a-z0-9_]*", key):
            raise ValueError(f"{label}:{number}: invalid .SRCINFO key {key!r}")
        values.setdefault(key, []).append(value)
    return values


def validate(values: dict[str, list[str]], expected_version: str | None = None) -> list[str]:
    errors: list[str] = []

    def require(condition: bool, message: str) -> None:
        if not condition:
            errors.append(message)

    require(values.get("pkgbase") == ["stitcher-bin"], "pkgbase must be stitcher-bin")
    require(values.get("pkgname") == ["stitcher-bin"], "pkgname must be stitcher-bin")
    versions = values.get("pkgver", [])
    require(len(versions) == 1 and bool(re.fullmatch(r"\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?", versions[0] if versions else "")), "pkgver must be one semantic release version")
    if expected_version is not None:
        require(versions == [expected_version], f"pkgver must equal {expected_version}")
    require(values.get("pkgrel") == ["1"], "pkgrel must be 1 for the first release recipe")
    require(values.get("arch") == ["x86_64"], "arch must be x86_64")
    require(values.get("license") == ["MIT"], "license must be MIT")
    require(values.get("url") == ["https://github.com/fs10102020/stitcher"], "url must be the canonical repository")
    require(set(values.get("depends", [])) == {"gtk3", "libglvnd", "ffmpeg"}, "depends must be exactly gtk3, libglvnd, and ffmpeg")
    sources = values.get("source", [])
    require(len(sources) == 4, "source must contain the release archive and three metadata files")
    require(len(values.get("sha256sums", [])) == 4, "sha256sums must contain four entries")
    require(all(re.fullmatch(r"[0-9a-f]{64}", value) for value in values.get("sha256sums", [])), "sha256sums must contain only lowercase SHA-256 values")
    require(not any("PLACEHOLDER" in value or value == "SKIP" for value in values.get("sha256sums", [])), "sha256sums must not contain placeholders or SKIP")
    release_name = f"stitcher-{versions[0]}-linux-x86_64.tar.xz" if versions else ""
    require(any(value.startswith(release_name + "::") for value in sources), "source must include the versioned Linux release archive")
    require(any("raw.githubusercontent.com/fs10102020/stitcher/v" in value for value in sources), "source must pin repository metadata to the release tag")
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("srcinfo", type=Path)
    parser.add_argument("--expected-version")
    args = parser.parse_args(argv)
    try:
        errors = validate(parse_srcinfo(args.srcinfo), args.expected_version)
    except (OSError, ValueError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    if errors:
        for error in errors:
            print(f"error: {error}", file=sys.stderr)
        return 1
    print(f"Validated AUR .SRCINFO: {args.srcinfo}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
