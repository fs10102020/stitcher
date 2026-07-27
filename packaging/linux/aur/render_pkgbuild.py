#!/usr/bin/env python3
"""Render a release-ready AUR PKGBUILD with deterministic SHA-256 sums."""

from __future__ import annotations

import argparse
import hashlib
import re
import sys
from pathlib import Path

AUR_DIR = Path(__file__).resolve().parent
LINUX_DIR = AUR_DIR.parent
PLACEHOLDERS = {
    "ARCHIVE_SHA256_PLACEHOLDER": None,
    "DESKTOP_SHA256_PLACEHOLDER": LINUX_DIR
    / "com.crossplatformstitch.Stitcher.desktop",
    "METAINFO_SHA256_PLACEHOLDER": LINUX_DIR
    / "com.crossplatformstitch.Stitcher.metainfo.xml",
    "ICON_SHA256_PLACEHOLDER": LINUX_DIR / "com.crossplatformstitch.Stitcher.svg",
}
SEMVER = re.compile(r"\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?")


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify_sidecar(archive: Path, digest: str) -> None:
    sidecar = Path(f"{archive}.sha256")
    if not sidecar.is_file():
        raise ValueError(f"release checksum sidecar is missing: {sidecar}")
    fields = sidecar.read_text(encoding="utf-8").strip().split()
    if len(fields) != 2:
        raise ValueError(f"invalid checksum sidecar: {sidecar}")
    expected, filename = fields
    if filename.lstrip("*") != archive.name:
        raise ValueError(
            f"checksum sidecar names {filename!r}, expected {archive.name!r}"
        )
    if expected.lower() != digest:
        raise ValueError(f"checksum sidecar does not match {archive.name}")


def render(template: str, version: str, archive: Path) -> str:
    if SEMVER.fullmatch(version) is None:
        raise ValueError(f"release version is not semver: {version!r}")
    expected_name = f"stitcher-{version}-linux-x86_64.tar.xz"
    if archive.name != expected_name:
        raise ValueError(
            f"archive must be named {expected_name!r}, got {archive.name!r}"
        )
    if not archive.is_file():
        raise ValueError(f"release archive is missing: {archive}")

    archive_digest = sha256(archive)
    verify_sidecar(archive, archive_digest)
    rendered, replacements = re.subn(
        r"(?m)^pkgver=.*$", f"pkgver={version}", template, count=1
    )
    if replacements != 1:
        raise ValueError("PKGBUILD template must contain exactly one pkgver assignment")

    values = {"ARCHIVE_SHA256_PLACEHOLDER": archive_digest}
    values.update(
        {
            placeholder: sha256(path)
            for placeholder, path in PLACEHOLDERS.items()
            if path is not None
        }
    )
    for placeholder, digest in values.items():
        if rendered.count(placeholder) != 1:
            raise ValueError(
                f"PKGBUILD template must contain {placeholder!r} exactly once"
            )
        rendered = rendered.replace(placeholder, digest)

    if "SKIP" in rendered or "PLACEHOLDER" in rendered:
        raise ValueError("rendered PKGBUILD contains an unverified source")
    sums = re.findall(r"(?<![0-9a-f])[0-9a-f]{64}(?![0-9a-f])", rendered)
    if len(sums) != len(PLACEHOLDERS):
        raise ValueError("rendered PKGBUILD does not contain four SHA-256 sums")
    return rendered


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", help="release version without the v prefix")
    parser.add_argument("archive", type=Path, help="immutable Linux release archive")
    parser.add_argument("output", type=Path, help="path for the rendered PKGBUILD")
    parser.add_argument(
        "--template",
        type=Path,
        default=AUR_DIR / "PKGBUILD",
        help="checked-in PKGBUILD template",
    )
    args = parser.parse_args()

    try:
        rendered = render(
            args.template.read_text(encoding="utf-8"),
            args.version,
            args.archive,
        )
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(rendered, encoding="utf-8")
    except (OSError, ValueError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    print(f"Rendered verified AUR recipe: {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
