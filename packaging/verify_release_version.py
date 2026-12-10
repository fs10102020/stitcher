#!/usr/bin/env python3
"""Fail a release when its tag and checked-in product versions disagree."""

from __future__ import annotations

import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import NoReturn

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


def fail(message: str) -> NoReturn:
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
    version = match.group(1)
    if VERSION_PATTERN.fullmatch(version) is None:
        fail(f"Cargo.toml workspace version is not semantic version syntax: {version!r}")
    return version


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


def plain_pubspec_version(pubspec: str, path: Path) -> str:
    match = re.search(r"(?m)^version:\s*([^\s#]+)\s*(?:#.*)?$", pubspec)
    if match is None:
        fail(f"{path} has no version")
    version = match.group(1)
    if VERSION_PATTERN.fullmatch(version) is None or "+" in version:
        fail(f"{path} version must be a plain semantic version")
    return version


def product_package_versions(root: Path) -> dict[str, str]:
    versions: dict[str, str] = {}
    packages = root / "packages"
    for pubspec in sorted(packages.glob("*/pubspec.yaml")):
        versions[str(pubspec.relative_to(root))] = plain_pubspec_version(
            pubspec.read_text(encoding="utf-8"), pubspec
        )
    return versions


def distribution_versions(root: Path) -> dict[str, str]:
    """Read the checked-in versions that describe the current distribution."""

    versions: dict[str, str] = {}
    fdroid = root / "packaging" / "fdroid" / "com.stitcher.stitcher.yml"
    fdroid_text = fdroid.read_text(encoding="utf-8")
    current = re.search(r"(?m)^CurrentVersion:\s*([^\s#]+)\s*$", fdroid_text)
    build_versions = re.findall(
        r"(?m)^  - versionName:\s*([^\s#]+)\s*$", fdroid_text
    )
    if current is None or not build_versions:
        fail(f"{fdroid} must declare CurrentVersion and at least one build")
    versions[f"{fdroid.relative_to(root)} CurrentVersion"] = current.group(1)
    versions[f"{fdroid.relative_to(root)} latest build"] = build_versions[-1]

    metainfo = root / "packaging" / "linux" / "com.crossplatformstitch.Stitcher.metainfo.xml"
    try:
        metainfo_root = ET.parse(metainfo).getroot()
    except ET.ParseError as exc:
        fail(f"{metainfo} is invalid XML: {exc}")
    releases = metainfo_root.find("releases")
    release_nodes = [] if releases is None else releases.findall("release")
    if not release_nodes or not release_nodes[-1].get("version"):
        fail(f"{metainfo} must declare a latest release version")
    versions[f"{metainfo.relative_to(root)} latest release"] = release_nodes[-1].get(
        "version", ""
    )

    pkgbuild = root / "packaging" / "linux" / "aur" / "PKGBUILD"
    pkgver = re.search(r"(?m)^pkgver=([^\s#]+)\s*$", pkgbuild.read_text(encoding="utf-8"))
    if pkgver is None:
        fail(f"{pkgbuild} has no pkgver")
    versions[str(pkgbuild.relative_to(root))] = pkgver.group(1)

    store_metadata = root / "packaging" / "store" / "STORE_METADATA.json"
    if store_metadata.is_file():
        try:
            store_doc = json.loads(store_metadata.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            fail(f"{store_metadata} is invalid JSON: {exc}")
        store_release = store_doc.get("release", {})
        store_version = store_release.get("version")
        if not isinstance(store_version, str) or not store_version:
            fail(f"{store_metadata} is missing release.version")
        versions[f"{store_metadata.relative_to(root)} release.version"] = store_version
    return versions


def store_version_code_mismatches(root: Path, flutter_code: int) -> list[str]:
    mismatches: list[str] = []
    store_metadata = root / "packaging" / "store" / "STORE_METADATA.json"
    if store_metadata.is_file():
        try:
            store_doc = json.loads(store_metadata.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            fail(f"{store_metadata} is invalid JSON: {exc}")
        store_code = store_doc.get("release", {}).get("androidVersionCode")
        if store_code != flutter_code:
            mismatches.append(
                f"{store_metadata.relative_to(root)} release.androidVersionCode="
                f"{store_code!r} (expected {flutter_code})"
            )
    changelog = (
        root
        / "apps"
        / "stitcher"
        / "android"
        / "fastlane"
        / "metadata"
        / "android"
        / "en-US"
        / "changelogs"
        / f"{flutter_code}.txt"
    )
    if not changelog.is_file() or not changelog.read_text(encoding="utf-8").strip():
        mismatches.append(f"missing or empty Fastlane changelog {changelog.relative_to(root)}")
    return mismatches


def consistency_mismatches(
    rust: str,
    flutter_name: str,
    package_versions: dict[str, str],
    checked_in_distribution_versions: dict[str, str],
) -> list[str]:
    expected_plain = rust.split("+", maxsplit=1)[0]
    mismatches = [
        f"Flutter versionName={flutter_name}"
        if flutter_name != expected_plain
        else ""
    ]
    mismatches.extend(
        f"{path}={version}"
        for path, version in package_versions.items()
        if version != expected_plain
    )
    mismatches.extend(
        f"{path}={version}"
        for path, version in checked_in_distribution_versions.items()
        if version != expected_plain
    )
    return [mismatch for mismatch in mismatches if mismatch]


def main() -> None:
    root = Path(__file__).resolve().parent.parent
    rust = workspace_version((root / "Cargo.toml").read_text(encoding="utf-8"))
    flutter_name, flutter_code = flutter_version(
        (root / "apps/stitcher/pubspec.yaml").read_text(encoding="utf-8")
    )

    package_versions = product_package_versions(root)
    dist_versions = distribution_versions(root)
    code_mismatches = store_version_code_mismatches(root, flutter_code)
    if len(sys.argv) == 2 and sys.argv[1] == "--self-consistent":
        mismatches = consistency_mismatches(
            rust,
            flutter_name,
            package_versions,
            dist_versions,
        )
        mismatches.extend(code_mismatches)
        if mismatches:
            fail(
                "Checked-in product and distribution versions disagree with "
                f"Rust workspace={rust}: "
                + ", ".join(mismatches)
            )
        print(
            f"Versions are internally consistent: version={rust} "
            f"Flutter={flutter_name} (versionCode {flutter_code}), "
            f"packages={len(package_versions)}."
        )
        return

    if len(sys.argv) == 2 and sys.argv[1] == "--print-current":
        print(rust)
        return

    if len(sys.argv) != 2:
        fail(
            "usage: verify_release_version.py VERSION | "
            "--self-consistent | --print-current"
        )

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
    mismatches.extend(
        f"{path}={version}"
        for path, version in package_versions.items()
        if version != requested_flutter_name
    )
    mismatches.extend(
        f"{path}={version}"
        for path, version in dist_versions.items()
        if version != requested_flutter_name
    )
    mismatches.extend(code_mismatches)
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
