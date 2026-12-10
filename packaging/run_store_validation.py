#!/usr/bin/env python3
"""Run bounded local distribution/store checks and write a typed receipt."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from pathlib import Path

from verify_msix_version import validate_sequence
from verify_release_version import flutter_version, workspace_version
from verify_srcinfo import validate as validate_srcinfo
from verify_srcinfo import parse_srcinfo

ROOT = Path(__file__).resolve().parent.parent
STORE = ROOT / "packaging" / "store"
CANONICAL_REPOSITORY = "https://github.com/fs10102020/stitcher"
PRIVACY_URL = f"{CANONICAL_REPOSITORY}/blob/main/PRIVACY.md"


def png_dimensions(path: Path) -> tuple[int, int]:
    header = path.read_bytes()[:24]
    if len(header) != 24 or header[:8] != b"\x89PNG\r\n\x1a\n" or header[12:16] != b"IHDR":
        raise ValueError(f"{path} is not a PNG with an IHDR header")
    return int.from_bytes(header[16:20], "big"), int.from_bytes(header[20:24], "big")


def require(condition: bool, message: str, errors: list[str]) -> None:
    if not condition:
        errors.append(message)


def validate_store_metadata() -> list[str]:
    errors: list[str] = []
    metadata_path = STORE / "STORE_METADATA.json"
    try:
        metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        return [f"store metadata cannot be read: {exc}"]
    require(metadata.get("schemaVersion") == 1, "store metadata schemaVersion must be 1", errors)
    product = metadata.get("product", {})
    release = metadata.get("release", {})
    privacy = metadata.get("privacy", {})
    listing = metadata.get("listing", {})
    require(product.get("repository") == CANONICAL_REPOSITORY, "store repository URL drifted", errors)
    require(product.get("androidApplicationId") == "com.stitcher.stitcher", "store Android application ID drifted", errors)
    require(product.get("flatpakApplicationId") == "com.crossplatformstitch.Stitcher", "store Flatpak application ID drifted", errors)
    require(product.get("windowsPackageIdentity") == "CrossPlatformStitch.Stitcher", "store Windows identity drifted", errors)
    expected_version = workspace_version((ROOT / "Cargo.toml").read_text(encoding="utf-8")).split("+", maxsplit=1)[0]
    _, expected_version_code = flutter_version(
        (ROOT / "apps" / "stitcher" / "pubspec.yaml").read_text(encoding="utf-8")
    )
    require(
        release.get("version") == expected_version
        and release.get("androidVersionCode") == expected_version_code,
        "store release version identity drifted",
        errors,
    )
    require(privacy.get("policyUrl") == PRIVACY_URL, "store privacy URL must use the stable GitHub policy path", errors)
    policy_path = ROOT / str(privacy.get("policyPath", ""))
    require(policy_path.is_file() and policy_path.read_text(encoding="utf-8").strip(), "store privacy policy file is missing or empty", errors)
    require(listing.get("defaultLocale") == "en-US", "store default locale must be en-US", errors)
    for key in ("titlePath", "shortDescriptionPath", "fullDescriptionPath", "changelogPath"):
        path = ROOT / str(listing.get(key, ""))
        require(path.is_file() and path.read_text(encoding="utf-8").strip(), f"store listing file is missing or empty: {key}", errors)
    locales = release.get("reviewedLocales")
    require(locales == ["en-US"], "store reviewedLocales must explicitly contain only en-US", errors)
    screenshots = listing.get("screenshots", [])
    require(isinstance(screenshots, list) and len(screenshots) >= 2, "store metadata needs at least two reviewed screenshot candidates", errors)
    for screenshot in screenshots:
        path = ROOT / str(screenshot.get("path", ""))
        try:
            width, height = png_dimensions(path)
        except (OSError, ValueError) as exc:
            errors.append(str(exc))
            continue
        require(width >= 320 and height >= 480, f"store screenshot is too small: {path}", errors)
        require(screenshot.get("reviewStatus") == "engineering-capture-requires-store-owner-review", f"store screenshot must retain review status: {path}", errors)
    graphic = listing.get("featureGraphic", {})
    graphic_path = ROOT / str(graphic.get("path", ""))
    source_path = ROOT / str(graphic.get("sourcePath", ""))
    require(source_path.is_file(), "feature graphic SVG source is missing", errors)
    try:
        width, height = png_dimensions(graphic_path)
    except (OSError, ValueError) as exc:
        errors.append(str(exc))
    else:
        require((width, height) == (1024, 500), "feature graphic must be exactly 1024x500", errors)
    require(graphic.get("reviewStatus") == "engineering-artwork-requires-store-owner-review", "feature graphic must retain review status", errors)
    rating = listing.get("contentRating", {})
    require(rating.get("system") == "IARC" and rating.get("recommendedRating") == "Everyone", "content rating recommendation is missing", errors)
    require(rating.get("questionnaireStatus") == "manual-store-questionnaire-required", "content rating must preserve manual questionnaire status", errors)
    return errors


def validate_appstream() -> tuple[list[str], dict[str, object]]:
    path = ROOT / "packaging" / "linux" / "com.crossplatformstitch.Stitcher.metainfo.xml"
    errors: list[str] = []
    try:
        root = ET.parse(path).getroot()
    except (OSError, ET.ParseError) as exc:
        return [f"AppStream parse failed: {exc}"], {"status": "failed", "reason": str(exc)}
    require(root.findtext("id") == "com.crossplatformstitch.Stitcher", "AppStream application ID drifted", errors)
    require(root.findtext("metadata_license") == "CC0-1.0", "AppStream metadata license must be CC0-1.0", errors)
    require(root.findtext("project_license") == "MIT", "AppStream project license must be MIT", errors)
    require(root.findtext("summary") and len(root.findtext("summary", "")) <= 90, "AppStream summary is missing or too long", errors)
    require(root.find("description/p") is not None, "AppStream description needs a paragraph", errors)
    require(root.find("launchable") is not None, "AppStream launchable is missing", errors)
    require(root.find("content_rating") is not None, "AppStream content rating is missing", errors)
    try:
        result = subprocess.run(
            ["appstreamcli", "validate", "--pedantic", str(path)],
            cwd=ROOT,
            text=True,
            capture_output=True,
            check=False,
            timeout=30,
        )
    except FileNotFoundError:
        message = "appstreamcli is unavailable; install the appstream package"
        errors.append(message)
        return errors, {
            "status": "failed",
            "exitCode": None,
            "reason": "appstreamcli_unavailable",
            "warnings": [],
        }
    if result.returncode != 0:
        errors.append(f"appstreamcli --pedantic failed: {result.stderr.strip() or result.stdout.strip()}")
    warnings = [line.strip() for line in (result.stdout + result.stderr).splitlines() if re.search(r"\b[PI]:", line)]
    return errors, {"status": "passed" if not errors else "failed", "exitCode": result.returncode, "warnings": warnings}


def validate_flatpak() -> list[str]:
    errors: list[str] = []
    manifest = ROOT / "packaging" / "linux" / "com.crossplatformstitch.Stitcher.yml"
    text = manifest.read_text(encoding="utf-8")
    for token in ("app-id: com.crossplatformstitch.Stitcher", "--filesystem=xdg-pictures:ro"):
        require(token in text, f"Flatpak manifest missing {token!r}", errors)
    build_script = ROOT / "packaging" / "linux" / "build_flatpak.sh"
    require('--collection-id="$app_id"' in build_script.read_text(encoding="utf-8"), "Flatpak build must bind the collection ID to the application ID", errors)
    for forbidden in ("--filesystem=home", "--filesystem=host", "--share=network"):
        require(forbidden not in text, f"Flatpak manifest grants forbidden {forbidden!r}", errors)
    ownership = STORE / "FLATHUB_OWNERSHIP.md"
    require(ownership.is_file() and "does not establish Flathub namespace ownership" in ownership.read_text(encoding="utf-8"), "Flatpak ownership boundary is missing", errors)
    return errors


def validate_aur() -> tuple[list[str], dict[str, object]]:
    errors: list[str] = []
    result_info: dict[str, object] = {"status": "unavailable", "reason": None}
    renderer = ROOT / "packaging" / "linux" / "aur" / "render_pkgbuild.py"
    version = workspace_version((ROOT / "Cargo.toml").read_text(encoding="utf-8")).split("+", maxsplit=1)[0]
    try:
        with tempfile.TemporaryDirectory(prefix="stitcher-store-aur-") as directory:
            temp = Path(directory)
            archive = temp / f"stitcher-{version}-linux-x86_64.tar.xz"
            archive.write_bytes(b"release-shaped AUR fixture\n")
            digest = hashlib.sha256(archive.read_bytes()).hexdigest()
            (Path(f"{archive}.sha256")).write_text(f"{digest}  {archive.name}\n", encoding="utf-8")
            rendered = temp / "PKGBUILD"
            render = subprocess.run([sys.executable, str(renderer), version, str(archive), str(rendered)], cwd=ROOT, text=True, capture_output=True, check=False, timeout=30)
            require(render.returncode == 0, f"AUR renderer failed: {render.stderr.strip()}", errors)
            if render.returncode == 0 and shutil.which("makepkg"):
                srcinfo = subprocess.run(["makepkg", "--printsrcinfo", "-p", str(rendered)], cwd=temp, text=True, capture_output=True, check=False, timeout=30)
                result_info.update({"status": "passed" if srcinfo.returncode == 0 else "failed", "makepkgExitCode": srcinfo.returncode})
                require(srcinfo.returncode == 0, f"makepkg --printsrcinfo failed: {srcinfo.stderr.strip()}", errors)
                if srcinfo.returncode == 0:
                    values = parse_srcinfo(srcinfo.stdout)
                    srcinfo_errors = validate_srcinfo(values, version)
                    errors.extend(f".SRCINFO: {error}" for error in srcinfo_errors)
            else:
                result_info["reason"] = "makepkg_unavailable"
    except (OSError, ValueError) as exc:
        errors.append(f"AUR validation failed: {exc}")
        result_info.update({"status": "failed", "reason": str(exc)})
    return errors, result_info


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args(argv)
    errors = validate_store_metadata()
    appstream_errors, appstream_receipt = validate_appstream()
    errors.extend(appstream_errors)
    errors.extend(validate_flatpak())
    aur_errors, aur_receipt = validate_aur()
    errors.extend(aur_errors)
    sequence_path = STORE / "msix_upgrade_sequence.json"
    sequence = json.loads(sequence_path.read_text(encoding="utf-8"))
    msix_errors = validate_sequence(sequence)
    errors.extend(f"MSIX: {error}" for error in msix_errors)
    receipt = {
        "schemaVersion": 1,
        "kind": "store_validation",
        "checkedAtUtc": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
        "status": "passed" if not errors else "failed",
        "localChecks": {
            "storeMetadata": "passed" if not validate_store_metadata() else "failed",
            "appstream": appstream_receipt,
            "flatpakManifest": "passed" if not validate_flatpak() else "failed",
            "aurSrcinfo": aur_receipt,
            "msixVersionSequence": "passed" if not msix_errors else "failed",
        },
        "externalGaps": [
            "fdroidserver_network_restricted_build",
            "clean_android_install_and_play_submission",
            "native_windows_install_upgrade_and_store_submission",
            "flathub_namespace_ownership_and_submission",
            "clean_arch_install_and_aur_submission",
            "two_person_store_review",
        ],
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(json.dumps(receipt, sort_keys=True))
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
