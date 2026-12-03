#!/usr/bin/env python3
"""Verify one Android APK/App Bundle against the release package contract."""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
import zipfile
from pathlib import Path

from artifact_content_policy import validate_zip_content

ANDROID_PACKAGE_ID = "com.stitcher.stitcher"
EXPECTED_ABIS = ("armeabi-v7a", "arm64-v8a", "x86_64")
EXPECTED_PERMISSIONS = frozenset(
    {
        "android.permission.FOREGROUND_SERVICE",
        "android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION",
        "android.permission.READ_EXTERNAL_STORAGE",
        "android.permission.READ_MEDIA_IMAGES",
        "android.permission.READ_MEDIA_VISUAL_USER_SELECTED",
        "android.permission.WRITE_EXTERNAL_STORAGE",
    }
)
BADGING_PATTERN = re.compile(
    r"(?m)^package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'"
)
PERMISSION_PATTERN = re.compile(r"(?m)^uses-permission: name='([^']+)'\s*$")
DIGEST_PATTERNS = (
    re.compile(r"(?im)SHA-256 digest:\s*([0-9A-Fa-f: ]+)"),
    re.compile(r"(?im)^\s*SHA256:\s*([0-9A-Fa-f: ]+)\s*$"),
)


def parse_badging(text: str) -> tuple[str, str, str]:
    matches = BADGING_PATTERN.findall(text)
    if len(matches) != 1:
        raise ValueError("aapt2 badging must contain exactly one package record")
    return matches[0]


def parse_permissions(text: str) -> frozenset[str]:
    return frozenset(PERMISSION_PATTERN.findall(text))


def normalize_digest(value: str) -> str:
    normalized = re.sub(r"[:\s]", "", value).upper()
    if re.fullmatch(r"[0-9A-F]{64}", normalized) is None:
        raise ValueError("certificate digest must normalize to exactly 64 hex characters")
    return normalized


def parse_single_digest(text: str) -> str:
    matches: list[str] = []
    for pattern in DIGEST_PATTERNS:
        matches.extend(pattern.findall(text))
    normalized = [normalize_digest(value) for value in matches]
    if len(normalized) != 1:
        raise ValueError("certificate output must contain exactly one SHA-256 digest")
    return normalized[0]


def run_tool(command: list[str], description: str) -> str:
    try:
        result = subprocess.run(
            command,
            check=False,
            capture_output=True,
            text=True,
        )
    except OSError as exc:
        raise ValueError(f"{description} could not start: {exc}") from exc
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip().splitlines()
        suffix = f": {detail[-1][:500]}" if detail else ""
        raise ValueError(f"{description} failed with exit code {result.returncode}{suffix}")
    return result.stdout


def verify(
    *,
    apk: Path,
    aab: Path,
    apksigner: Path,
    aapt2: Path,
    expected_digest: str,
    expected_version: str,
    expected_version_code: str,
) -> list[str]:
    errors: list[str] = []
    try:
        expected = normalize_digest(expected_digest)
    except ValueError as exc:
        errors.append(f"expected Android certificate digest is invalid: {exc}")
        return errors
    if not re.fullmatch(r"[1-9][0-9]*", expected_version_code):
        errors.append("expected Android version code is not a positive integer")
    for path, description in ((apk, "APK"), (aab, "AAB")):
        if not path.is_file():
            errors.append(f"Android {description} is missing: {path}")
    if errors:
        return errors

    try:
        apk_output = run_tool(
            [str(apksigner), "verify", "--verbose", "--print-certs", str(apk)],
            "apksigner",
        )
        apk_digest = parse_single_digest(apk_output)
        if apk_digest != expected:
            errors.append("APK signer certificate digest does not match the pinned digest")

        run_tool(["jarsigner", "-verify", "-strict", str(aab)], "jarsigner")
        aab_output = run_tool(
            ["keytool", "-printcert", "-jarfile", str(aab)],
            "keytool",
        )
        aab_digest = parse_single_digest(aab_output)
        if aab_digest != expected:
            errors.append("AAB signer certificate digest does not match the pinned digest")

        badging = parse_badging(
            run_tool([str(aapt2), "dump", "badging", str(apk)], "aapt2 badging")
        )
        package_name, version_code, version_name = badging
        if (package_name, version_code, version_name) != (
            ANDROID_PACKAGE_ID,
            expected_version_code,
            expected_version,
        ):
            errors.append(
                "APK package metadata does not match the exact release identity, "
                "version, and version code"
            )
        actual_permissions = parse_permissions(
            run_tool([str(aapt2), "dump", "permissions", str(apk)], "aapt2 permissions")
        )
        if actual_permissions != EXPECTED_PERMISSIONS:
            errors.append(
                "APK permissions differ from the exact allowlist: "
                f"actual={sorted(actual_permissions)!r} expected={sorted(EXPECTED_PERMISSIONS)!r}"
            )
    except ValueError as exc:
        errors.append(str(exc))

    try:
        with zipfile.ZipFile(apk) as archive:
            names = set(archive.namelist())
        missing_abis = [f"lib/{abi}/" for abi in EXPECTED_ABIS if not any(
            name.startswith(f"lib/{abi}/") for name in names
        )]
        if missing_abis:
            errors.append("APK is missing required native ABIs: " + ", ".join(missing_abis))
    except (OSError, zipfile.BadZipFile) as exc:
        errors.append(f"APK native ABI inventory failed: {exc}")

    validate_zip_content(
        apk,
        errors,
        "Android APK",
        allowed_executables=(),
        shared_library_prefixes=("lib",),
    )
    validate_zip_content(
        aab,
        errors,
        "Android App Bundle",
        allowed_executables=(),
        shared_library_prefixes=("base/lib",),
    )
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", type=Path, required=True)
    parser.add_argument("--aab", type=Path, required=True)
    parser.add_argument("--apksigner", type=Path, required=True)
    parser.add_argument("--aapt2", type=Path, required=True)
    parser.add_argument("--expected-digest", required=True)
    parser.add_argument("--expected-version", required=True)
    parser.add_argument("--expected-version-code", required=True)
    args = parser.parse_args(argv)
    errors = verify(
        apk=args.apk,
        aab=args.aab,
        apksigner=args.apksigner,
        aapt2=args.aapt2,
        expected_digest=args.expected_digest,
        expected_version=args.expected_version,
        expected_version_code=args.expected_version_code,
    )
    if errors:
        for error in errors:
            print(f"error: {error}", file=sys.stderr)
        return 1
    print("Verified Android APK/AAB signatures, identity, permissions, ABIs, and content policy.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
