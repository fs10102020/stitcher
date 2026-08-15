#!/usr/bin/env python3
"""Generate the release-shaped AUR ``.SRCINFO`` from a rendered PKGBUILD."""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path


def assignment(text: str, name: str) -> str:
    match = re.search(rf"(?m)^{re.escape(name)}=([^\n]+)$", text)
    if match is None:
        raise ValueError(f"PKGBUILD is missing {name}")
    value = match.group(1).strip()
    if value.startswith(("'", '"')) and value.endswith(value[0]):
        value = value[1:-1]
    return value


def array_assignment(text: str, name: str) -> list[str]:
    match = re.search(rf"(?ms)^{re.escape(name)}=\((.*?)\)", text)
    if match is None:
        raise ValueError(f"PKGBUILD is missing {name} array")
    return re.findall(r"'([^']+)'|\"([^\"]+)\"", match.group(1))


def flatten(values: list[tuple[str, str]]) -> list[str]:
    return [first or second for first, second in values]


def render(text: str) -> str:
    pkgname = assignment(text, "pkgname")
    fields = [
        ("pkgbase", pkgname),
        ("pkgdesc", assignment(text, "pkgdesc")),
        ("pkgver", assignment(text, "pkgver")),
        ("pkgrel", assignment(text, "pkgrel")),
        ("url", assignment(text, "url")),
    ]
    arch = flatten(array_assignment(text, "arch"))
    licenses = flatten(array_assignment(text, "license"))
    depends = flatten(array_assignment(text, "depends"))
    sources = flatten(array_assignment(text, "source"))
    sums = flatten(array_assignment(text, "sha256sums"))
    lines = [f"{key} = {value}" for key, value in fields]
    lines.extend(f"arch = {value}" for value in arch)
    lines.extend(f"license = {value}" for value in licenses)
    lines.extend(f"depends = {value}" for value in depends)
    lines.extend(f"source = {value}" for value in sources)
    lines.extend(f"sha256sums = {value}" for value in sums)
    lines.append(f"pkgname = {pkgname}")
    return "\n".join(lines) + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pkgbuild", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args(argv)
    try:
        output = render(args.pkgbuild.read_text(encoding="utf-8"))
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(output, encoding="utf-8")
    except (OSError, ValueError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    print(f"Generated AUR .SRCINFO: {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
