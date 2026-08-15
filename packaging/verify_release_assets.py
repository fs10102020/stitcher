#!/usr/bin/env python3
"""Validate the exact asset set for one public GitHub Release."""

from __future__ import annotations

import argparse
import hashlib
import os
import re
import struct
import sys
import tarfile
import xml.etree.ElementTree as ET
import zipfile
from collections import Counter
from pathlib import Path, PurePosixPath

from artifact_content_policy import (
    validate_binary_file,
    validate_tar_content,
    validate_zip_content,
)
from verify_srcinfo import parse_srcinfo, validate as validate_srcinfo

VERSION_PATTERN = re.compile(
    r"(?:0|[1-9][0-9]*)\."
    r"(?:0|[1-9][0-9]*)\."
    r"(?:0|[1-9][0-9]*)"
    r"(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?"
    r"(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?"
)
SIDECAR_PATTERN = re.compile(r"([0-9a-f]{64})  ([A-Za-z0-9._+-]+)\n")
ANDROID_PACKAGE_ID = "com.stitcher.stitcher"
WINDOWS_PACKAGE_IDENTITY = "CrossPlatformStitch.Stitcher"


def platform_payload_names(version: str) -> tuple[str, ...]:
    return (
        f"stitcher-{version}-android-universal.apk",
        f"stitcher-{version}-android-universal.apk.sha256",
        f"stitcher-{version}-android.aab",
        f"stitcher-{version}-android.aab.sha256",
        f"stitcher-{version}-linux-x86_64.tar.xz",
        f"stitcher-{version}-linux-x86_64.tar.xz.sha256",
        f"stitcher-{version}-linux-x86_64.PKGBUILD",
        f"stitcher-{version}-linux-x86_64.SRCINFO",
        f"stitcher-{version}-linux-x86_64.AppImage",
        f"stitcher-{version}-linux-x86_64.AppImage.sha256",
        f"stitcher-{version}-linux-x86_64.flatpak",
        f"stitcher-{version}-linux-x86_64.flatpak.sha256",
        f"stitcher-{version}-windows-x86_64.zip",
        f"stitcher-{version}-windows-x86_64.zip.sha256",
        f"stitcher-{version}-windows-x86_64-setup.exe",
        f"stitcher-{version}-windows-x86_64-setup.exe.sha256",
        f"stitcher-{version}-windows-x86_64.msix",
        f"stitcher-{version}-windows-x86_64.msix.sha256",
    )


def evidence_names(version: str) -> tuple[str, ...]:
    return (
        f"stitcher-{version}-sbom.cdx.json",
        f"stitcher-{version}-sbom.cdx.json.sha256",
        f"stitcher-{version}-provenance.json",
        f"stitcher-{version}-provenance.json.sha256",
    )


def payload_names(version: str) -> tuple[str, ...]:
    """Return every public release asset, including evidence documents."""

    return platform_payload_names(version) + evidence_names(version)


def provenance_subject_names(version: str) -> tuple[str, ...]:
    """Return assets whose bytes are bound by the local provenance record.

    The provenance document cannot contain its own digest, its sidecar, or the
    combined manifest without a circular hash.  The SBOM and every platform
    asset/sidecar are direct subjects; the final combined manifest verifies the
    complete release directory separately.
    """

    return platform_payload_names(version) + (evidence_names(version)[0],)


def manifest_name(version: str) -> str:
    return f"stitcher-{version}-SHA256SUMS.txt"


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def require_flat_regular_files(directory: Path, expected: set[str]) -> list[str]:
    errors: list[str] = []
    actual: set[str] = set()
    for path in directory.iterdir():
        if path.is_symlink():
            errors.append(f"release asset must not be a symlink: {path.name}")
        elif not path.is_file():
            errors.append(f"release asset directory must be flat: {path.name}")
        else:
            actual.add(path.name)
            if path.stat().st_size == 0:
                errors.append(f"release asset is empty: {path.name}")
    missing = sorted(expected - actual)
    unexpected = sorted(actual - expected)
    if missing:
        errors.append("missing release assets: " + ", ".join(missing))
    if unexpected:
        errors.append("unexpected release assets: " + ", ".join(unexpected))
    return errors


def verify_sidecar(sidecar: Path, errors: list[str]) -> None:
    try:
        contents = sidecar.read_text(encoding="ascii")
    except (OSError, UnicodeError) as exc:
        errors.append(f"cannot read checksum sidecar {sidecar.name}: {exc}")
        return
    match = SIDECAR_PATTERN.fullmatch(contents)
    if match is None:
        errors.append(
            f"checksum sidecar must contain one lowercase SHA-256 line: {sidecar.name}"
        )
        return
    expected_digest, target_name = match.groups()
    expected_target = sidecar.name.removesuffix(".sha256")
    if target_name != expected_target:
        errors.append(
            f"checksum sidecar {sidecar.name} names {target_name}, expected {expected_target}"
        )
        return
    target = sidecar.parent / target_name
    if not target.is_file() or target.is_symlink():
        errors.append(f"checksum target is missing or invalid: {target_name}")
        return
    if sha256(target) != expected_digest:
        errors.append(f"SHA-256 mismatch for {target_name}")


def archive_name_is_safe(name: str) -> bool:
    if not name or "\\" in name:
        return False
    path = PurePosixPath(name)
    return not path.is_absolute() and ".." not in path.parts


def inspect_zip(
    path: Path,
    required: set[str],
    errors: list[str],
    description: str,
) -> dict[str, bytes]:
    selected: dict[str, bytes] = {}
    try:
        with zipfile.ZipFile(path) as archive:
            infos = archive.infolist()
            names = [info.filename for info in infos]
            duplicates = sorted(
                name for name, count in Counter(names).items() if count > 1
            )
            if duplicates:
                errors.append(
                    f"{description} contains duplicate entries: " + ", ".join(duplicates)
                )
            unsafe = sorted({name for name in names if not archive_name_is_safe(name)})
            if unsafe:
                errors.append(
                    f"{description} contains unsafe paths: " + ", ".join(unsafe)
                )
            missing = sorted(required - set(names))
            if missing:
                errors.append(
                    f"{description} is missing required entries: " + ", ".join(missing)
                )
            damaged = archive.testzip()
            if damaged is not None:
                errors.append(f"{description} contains a corrupt member: {damaged}")
            for name in required & set(names):
                info = archive.getinfo(name)
                with archive.open(info) as member:
                    selected[name] = member.read(min(info.file_size, 4 * 1024 * 1024))
    except (OSError, zipfile.BadZipFile, RuntimeError) as exc:
        errors.append(f"{description} is not a valid ZIP package: {exc}")
    return selected


def verify_build_metadata(
    data: bytes,
    version: str,
    platform: str,
    errors: list[str],
    description: str,
    *,
    expected_commit_sha: str | None = None,
    expected_source_date_epoch: int | None = None,
    expected_flutter_version: str | None = None,
) -> None:
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        errors.append(f"{description} build metadata is not UTF-8")
        return
    fields: dict[str, str] = {}
    for line in text.splitlines():
        key, separator, value = line.partition(": ")
        if separator:
            if key in fields:
                errors.append(f"{description} build metadata repeats {key}")
            fields[key] = value
    expected = {
        "Product": "Cross-Platform Stitch",
        "Version": version,
        "Platform": platform,
        "Privacy-Policy": "https://github.com/fs10102020/stitcher/blob/main/PRIVACY.md",
        "Checksum-Manifest": f"https://github.com/fs10102020/stitcher/releases/download/v{version}/stitcher-{version}-SHA256SUMS.txt",
        "SBOM": f"https://github.com/fs10102020/stitcher/releases/download/v{version}/stitcher-{version}-sbom.cdx.json",
        "Provenance": f"https://github.com/fs10102020/stitcher/releases/download/v{version}/stitcher-{version}-provenance.json",
    }
    if expected_commit_sha is not None:
        expected["Commit"] = expected_commit_sha
    if expected_source_date_epoch is not None:
        expected["Source-Date-Epoch"] = str(expected_source_date_epoch)
    if expected_flutter_version is not None:
        expected["Flutter"] = expected_flutter_version
    for key, expected_value in expected.items():
        if fields.get(key) != expected_value:
            errors.append(
                f"{description} build metadata has {key}={fields.get(key)!r}, "
                f"expected {expected_value!r}"
            )


def verify_android_packages(directory: Path, version: str, errors: list[str]) -> None:
    apk = directory / f"stitcher-{version}-android-universal.apk"
    inspect_zip(
        apk,
        {"AndroidManifest.xml", "classes.dex"},
        errors,
        "Android APK",
    )
    if apk.is_file():
        validate_zip_content(
            apk,
            errors,
            "Android APK",
            allowed_executables=(),
            shared_library_prefixes=("lib",),
        )
    aab = directory / f"stitcher-{version}-android.aab"
    inspect_zip(
        aab,
        {"BundleConfig.pb", "base/manifest/AndroidManifest.xml"},
        errors,
        "Android App Bundle",
    )
    if aab.is_file():
        validate_zip_content(
            aab,
            errors,
            "Android App Bundle",
            allowed_executables=(),
            shared_library_prefixes=("base/lib",),
        )


def verify_linux_archive(
    directory: Path,
    version: str,
    errors: list[str],
    *,
    expected_commit_sha: str | None = None,
    expected_source_date_epoch: int | None = None,
    expected_flutter_version: str | None = None,
) -> None:
    archive_path = directory / f"stitcher-{version}-linux-x86_64.tar.xz"
    required = {
        "CrossPlatformStitch/stitcher",
        "CrossPlatformStitch/stitch-cli",
        "CrossPlatformStitch/BUILD-METADATA.txt",
    }
    try:
        with tarfile.open(archive_path, mode="r:xz") as archive:
            members = archive.getmembers()
            names = [member.name for member in members]
            duplicates = sorted(
                name for name, count in Counter(names).items() if count > 1
            )
            if duplicates:
                errors.append(
                    "Linux tar archive contains duplicate entries: "
                    + ", ".join(duplicates)
                )
            unsafe: list[str] = []
            for member in members:
                if not archive_name_is_safe(member.name):
                    unsafe.append(member.name)
                if member.issym() or member.islnk():
                    target = PurePosixPath(member.name).parent / member.linkname
                    if member.linkname.startswith("/") or ".." in target.parts:
                        unsafe.append(f"{member.name} -> {member.linkname}")
            if unsafe:
                errors.append(
                    "Linux tar archive contains unsafe paths: "
                    + ", ".join(sorted(set(unsafe)))
                )
            missing = sorted(required - set(names))
            if missing:
                errors.append(
                    "Linux tar archive is missing required entries: "
                    + ", ".join(missing)
                )
            for name in required - {"CrossPlatformStitch/BUILD-METADATA.txt"}:
                if name in names:
                    member = archive.getmember(name)
                    if not member.isfile() or member.mode & 0o111 == 0:
                        errors.append(f"Linux tar executable is invalid: {name}")
            if not any(name.startswith("CrossPlatformStitch/data/") for name in names):
                errors.append("Linux tar archive does not contain Flutter data")
            if not any(name.startswith("CrossPlatformStitch/lib/") for name in names):
                errors.append("Linux tar archive does not contain Flutter libraries")
            if "CrossPlatformStitch/BUILD-METADATA.txt" in names:
                metadata_member = archive.getmember(
                    "CrossPlatformStitch/BUILD-METADATA.txt"
                )
                if metadata_member.isfile():
                    metadata = archive.extractfile(metadata_member)
                    if metadata is not None:
                        verify_build_metadata(
                            metadata.read(16 * 1024),
                            version,
                            "linux-x86_64",
                            errors,
                            "Linux tar archive",
                            expected_commit_sha=expected_commit_sha,
                            expected_source_date_epoch=expected_source_date_epoch,
                            expected_flutter_version=expected_flutter_version,
                        )
    except (OSError, tarfile.TarError) as exc:
        errors.append(f"Linux tar archive is invalid: {exc}")
    if archive_path.is_file():
        validate_tar_content(
            archive_path,
            errors,
            "Linux tar archive",
            allowed_executables=(
                "CrossPlatformStitch/stitcher",
                "CrossPlatformStitch/stitch-cli",
            ),
            shared_library_prefixes=("CrossPlatformStitch/lib",),
        )


def verify_aur_srcinfo(directory: Path, version: str, errors: list[str]) -> None:
    path = directory / f"stitcher-{version}-linux-x86_64.SRCINFO"
    try:
        values = parse_srcinfo(path)
    except (OSError, ValueError) as exc:
        errors.append(f"AUR .SRCINFO is invalid: {exc}")
        return
    errors.extend(f"AUR .SRCINFO: {error}" for error in validate_srcinfo(values, version))


def verify_appimage(directory: Path, version: str, errors: list[str]) -> None:
    path = directory / f"stitcher-{version}-linux-x86_64.AppImage"
    try:
        with path.open("rb") as source:
            header = source.read(11)
        if header != b"\x7fELF\x02\x01\x01\x00AI\x02":
            errors.append("AppImage is not a type-2 x86_64 AppImage")
        if path.stat().st_size < 4096:
            errors.append("AppImage is implausibly small")
    except OSError as exc:
        errors.append(f"cannot inspect AppImage: {exc}")
    if path.is_file():
        validate_binary_file(path, errors, "AppImage")


def verify_flatpak(directory: Path, version: str, errors: list[str]) -> None:
    path = directory / f"stitcher-{version}-linux-x86_64.flatpak"
    expected_ref = b"app/com.crossplatformstitch.Stitcher/x86_64/stable\x00"
    try:
        with path.open("rb") as source:
            header = source.read(128 * 1024)
        if not header.startswith(b"flatpak\x00"):
            errors.append("Flatpak bundle has an invalid single-file bundle header")
        if expected_ref not in header:
            errors.append("Flatpak bundle does not declare the expected application ref")
        if b"[Application]" not in header:
            errors.append("Flatpak bundle does not contain application metadata")
        if path.stat().st_size < 4096:
            errors.append("Flatpak bundle is implausibly small")
    except OSError as exc:
        errors.append(f"cannot inspect Flatpak bundle: {exc}")
    if path.is_file():
        validate_binary_file(path, errors, "Flatpak bundle")


def verify_windows_bundle(
    directory: Path,
    version: str,
    errors: list[str],
    *,
    expected_commit_sha: str | None = None,
    expected_source_date_epoch: int | None = None,
    expected_flutter_version: str | None = None,
) -> None:
    path = directory / f"stitcher-{version}-windows-x86_64.zip"
    entries = inspect_zip(
        path,
        {
            "CrossPlatformStitch/stitcher.exe",
            "CrossPlatformStitch/stitch-cli.exe",
            "CrossPlatformStitch/BUILD-METADATA.txt",
        },
        errors,
        "Windows portable ZIP",
    )
    for name in (
        "CrossPlatformStitch/stitcher.exe",
        "CrossPlatformStitch/stitch-cli.exe",
    ):
        data = entries.get(name)
        if data is not None and not data.startswith(b"MZ"):
            errors.append(f"Windows portable ZIP contains a non-PE executable: {name}")
    if path.is_file():
        validate_zip_content(
            path,
            errors,
            "Windows portable ZIP",
            allowed_executables=(
                "CrossPlatformStitch/stitcher.exe",
                "CrossPlatformStitch/stitch-cli.exe",
            ),
            shared_library_prefixes=("",),
        )
    metadata = entries.get("CrossPlatformStitch/BUILD-METADATA.txt")
    if metadata is not None:
        verify_build_metadata(
            metadata,
            version,
            "windows-x86_64",
            errors,
            "Windows portable ZIP",
            expected_commit_sha=expected_commit_sha,
            expected_source_date_epoch=expected_source_date_epoch,
            expected_flutter_version=expected_flutter_version,
        )


def verify_embedded_authenticode(path: Path, errors: list[str]) -> None:
    """Require a structurally valid embedded PE Authenticode certificate table.

    Cryptographic trust and timestamp validity are checked by SignTool in the
    Windows workflow and osslsigncode in the publication workflow. This parser
    keeps the platform-independent release validator from accepting an
    unsigned setup executable before either native verifier is reached.
    """

    try:
        file_size = path.stat().st_size
        with path.open("rb") as source:
            dos_header = source.read(64)
            if len(dos_header) < 64 or dos_header[:2] != b"MZ":
                errors.append("Windows setup executable does not have a PE header")
                return
            pe_offset = struct.unpack_from("<I", dos_header, 0x3C)[0]
            if pe_offset < 64 or pe_offset + 24 > file_size:
                errors.append("Windows setup executable has an invalid PE header offset")
                return

            source.seek(pe_offset)
            pe_header = source.read(24)
            if len(pe_header) != 24 or pe_header[:4] != b"PE\0\0":
                errors.append("Windows setup executable has an invalid PE signature")
                return
            optional_size = struct.unpack_from("<H", pe_header, 20)[0]
            optional_header = source.read(optional_size)
            if len(optional_header) != optional_size or optional_size < 2:
                errors.append("Windows setup executable has a truncated PE optional header")
                return

            magic = struct.unpack_from("<H", optional_header)[0]
            if magic == 0x10B:
                directory_count_offset = 92
                directories_offset = 96
            elif magic == 0x20B:
                directory_count_offset = 108
                directories_offset = 112
            else:
                errors.append("Windows setup executable has an unsupported PE format")
                return

            security_directory_offset = directories_offset + 4 * 8
            if optional_size < security_directory_offset + 8:
                errors.append(
                    "Windows setup executable has no embedded Authenticode certificate"
                )
                return
            directory_count = struct.unpack_from(
                "<I", optional_header, directory_count_offset
            )[0]
            if directory_count <= 4:
                errors.append(
                    "Windows setup executable has no embedded Authenticode certificate"
                )
                return
            certificate_offset, certificate_size = struct.unpack_from(
                "<II", optional_header, security_directory_offset
            )
            if certificate_offset == 0 or certificate_size == 0:
                errors.append(
                    "Windows setup executable has no embedded Authenticode certificate"
                )
                return
            if (
                certificate_offset % 8 != 0
                or certificate_size < 8
                or certificate_offset + certificate_size > file_size
            ):
                errors.append(
                    "Windows setup executable has a malformed Authenticode certificate table"
                )
                return

            source.seek(certificate_offset)
            certificate_header = source.read(8)
            if len(certificate_header) != 8:
                errors.append(
                    "Windows setup executable has a truncated Authenticode certificate"
                )
                return
            certificate_length, revision, certificate_type = struct.unpack(
                "<IHH", certificate_header
            )
            if (
                certificate_length <= 8
                or certificate_length > certificate_size
                or certificate_offset + certificate_length > file_size
                or revision not in (0x0100, 0x0200)
                or certificate_type != 0x0002
            ):
                errors.append(
                    "Windows setup executable has an invalid Authenticode WIN_CERTIFICATE"
                )
    except (OSError, struct.error) as exc:
        errors.append(f"cannot inspect Windows setup Authenticode signature: {exc}")


def verify_windows_installer(directory: Path, version: str, errors: list[str]) -> None:
    path = directory / f"stitcher-{version}-windows-x86_64-setup.exe"
    try:
        if path.stat().st_size < 4096:
            errors.append("Windows setup executable is implausibly small")
    except OSError as exc:
        errors.append(f"cannot inspect Windows setup executable: {exc}")
        return
    verify_embedded_authenticode(path, errors)
    validate_binary_file(path, errors, "Windows setup executable")


def verify_msix(
    directory: Path,
    version: str,
    errors: list[str],
    expected_identity: str,
    *,
    expected_commit_sha: str | None = None,
    expected_source_date_epoch: int | None = None,
    expected_flutter_version: str | None = None,
) -> None:
    path = directory / f"stitcher-{version}-windows-x86_64.msix"
    required = {
        "[Content_Types].xml",
        "AppxManifest.xml",
        "AppxBlockMap.xml",
        "AppxSignature.p7x",
        "BUILD-METADATA.txt",
        "stitcher.exe",
        "stitch-cli.exe",
        "Assets/StoreLogo.png",
        "Assets/Square44x44Logo.png",
        "Assets/Square150x150Logo.png",
        "Assets/Wide310x150Logo.png",
        "Assets/Square310x310Logo.png",
    }
    entries = inspect_zip(path, required, errors, "MSIX package")
    if path.is_file():
        validate_zip_content(
            path,
            errors,
            "MSIX package",
            allowed_executables=("stitcher.exe", "stitch-cli.exe"),
            shared_library_prefixes=("",),
        )
    for name in ("stitcher.exe", "stitch-cli.exe"):
        data = entries.get(name)
        if data is not None and not data.startswith(b"MZ"):
            errors.append(f"MSIX package contains a non-PE executable: {name}")
    for name in (
        "Assets/StoreLogo.png",
        "Assets/Square44x44Logo.png",
        "Assets/Square150x150Logo.png",
        "Assets/Wide310x150Logo.png",
        "Assets/Square310x310Logo.png",
    ):
        data = entries.get(name)
        if data is not None and not data.startswith(b"\x89PNG\r\n\x1a\n"):
            errors.append(f"MSIX logo is not a PNG image: {name}")
    signature = entries.get("AppxSignature.p7x")
    if signature is not None and len(signature) < 128:
        errors.append("MSIX signature payload is implausibly small")

    manifest = entries.get("AppxManifest.xml")
    if manifest is None:
        return
    try:
        root = ET.fromstring(manifest)
    except ET.ParseError as exc:
        errors.append(f"MSIX AppxManifest.xml is invalid: {exc}")
        return
    foundation = "{http://schemas.microsoft.com/appx/manifest/foundation/windows10}"
    uap = "{http://schemas.microsoft.com/appx/manifest/uap/windows10}"
    rescap = (
        "{http://schemas.microsoft.com/appx/manifest/foundation/windows10/"
        "restrictedcapabilities}"
    )
    identity = root.find(f"{foundation}Identity")
    if identity is None:
        errors.append("MSIX manifest has no package identity")
    else:
        package_name = identity.get("Name", "")
        publisher = identity.get("Publisher", "")
        package_version = identity.get("Version", "")
        if not re.fullmatch(r"[A-Za-z0-9.-]{3,50}", package_name):
            errors.append("MSIX manifest package identity name is invalid")
        if package_name != expected_identity:
            errors.append(
                f"MSIX manifest package identity is {package_name!r}, "
                f"expected {expected_identity!r}"
            )
        if not publisher or "@@" in publisher:
            errors.append("MSIX manifest publisher is missing or unresolved")
        core = re.split(r"[-+]", version, maxsplit=1)[0]
        parts = package_version.split(".")
        if (
            len(parts) != 4
            or not all(part.isdigit() and int(part) <= 65535 for part in parts)
            or ".".join(parts[:3]) != core
        ):
            errors.append("MSIX manifest version does not match the release")
        elif version == core and parts[3] != "65535":
            errors.append("stable MSIX manifest must use revision 65535")
        if identity.get("ProcessorArchitecture") != "x64":
            errors.append("MSIX manifest architecture is not x64")
    application = root.find(f"{foundation}Applications/{foundation}Application")
    if application is None or application.get("Executable") != "stitcher.exe":
        errors.append("MSIX manifest does not launch stitcher.exe")
    visual = (
        application.find(f"{uap}VisualElements") if application is not None else None
    )
    if visual is None:
        errors.append("MSIX manifest has no visual identity")
    capability = root.find(f"{foundation}Capabilities/{rescap}Capability")
    if capability is None or capability.get("Name") != "runFullTrust":
        errors.append("MSIX manifest does not declare runFullTrust")
    capabilities = {
        node.get("Name")
        for node in root.findall(f"{foundation}Capabilities/{rescap}Capability")
    }
    if capabilities != {"runFullTrust"}:
        errors.append("MSIX manifest declares unexpected capabilities")
    file_types = {
        node.text
        for node in root.findall(f".//{uap}FileType")
        if node.text is not None
    }
    if not {".png", ".jpg", ".jpeg"}.issubset(file_types):
        errors.append("MSIX manifest lacks PNG/JPEG file associations")

    for xml_name in ("[Content_Types].xml", "AppxBlockMap.xml"):
        data = entries.get(xml_name)
        if data is not None:
            try:
                ET.fromstring(data)
            except ET.ParseError as exc:
                errors.append(f"MSIX {xml_name} is invalid XML: {exc}")
    metadata = entries.get("BUILD-METADATA.txt")
    if metadata is not None:
        verify_build_metadata(
            metadata,
            version,
            "windows-x86_64-msix",
            errors,
            "MSIX package",
            expected_commit_sha=expected_commit_sha,
            expected_source_date_epoch=expected_source_date_epoch,
            expected_flutter_version=expected_flutter_version,
        )


def verify_payload_structures(
    directory: Path,
    version: str,
    errors: list[str],
    expected_windows_identity: str,
    *,
    expected_commit_sha: str | None = None,
    expected_source_date_epoch: int | None = None,
    expected_flutter_version: str | None = None,
) -> None:
    verify_android_packages(directory, version, errors)
    verify_linux_archive(
        directory,
        version,
        errors,
        expected_commit_sha=expected_commit_sha,
        expected_source_date_epoch=expected_source_date_epoch,
        expected_flutter_version=expected_flutter_version,
    )
    verify_aur_srcinfo(directory, version, errors)
    verify_appimage(directory, version, errors)
    verify_flatpak(directory, version, errors)
    verify_windows_bundle(
        directory,
        version,
        errors,
        expected_commit_sha=expected_commit_sha,
        expected_source_date_epoch=expected_source_date_epoch,
        expected_flutter_version=expected_flutter_version,
    )
    verify_windows_installer(directory, version, errors)
    verify_msix(
        directory,
        version,
        errors,
        expected_windows_identity,
        expected_commit_sha=expected_commit_sha,
        expected_source_date_epoch=expected_source_date_epoch,
        expected_flutter_version=expected_flutter_version,
    )


def verify_evidence_documents(
    directory: Path,
    version: str,
    errors: list[str],
    *,
    expected_commit_sha: str | None = None,
    expected_source_date_epoch: int | None = None,
    expected_flutter_version: str | None = None,
) -> None:
    """Validate the commit-bound SBOM and checksum provenance documents."""

    # These imports stay local because generate_provenance reuses the release
    # asset naming contract from this module.
    from generate_provenance import validate_document as validate_provenance
    from generate_sbom import load_json, validate_document as validate_sbom

    sbom_path = directory / evidence_names(version)[0]
    try:
        sbom = load_json(sbom_path)
        errors.extend(f"SBOM: {error}" for error in validate_sbom(sbom))
        metadata = sbom.get("metadata", {})
        properties = {
            item.get("name"): item.get("value")
            for item in metadata.get("properties", [])
            if isinstance(item, dict)
        }
        if expected_commit_sha is not None and properties.get("stitcher:commit-sha") != expected_commit_sha:
            errors.append("SBOM commit property does not match the candidate commit")
        if expected_source_date_epoch is not None and properties.get("stitcher:source-date-epoch") != str(expected_source_date_epoch):
            errors.append("SBOM source-date-epoch property does not match the candidate commit")
        if expected_flutter_version is not None and properties.get("stitcher:flutter-version") != expected_flutter_version:
            errors.append("SBOM Flutter property does not match the release toolchain")
    except (OSError, ValueError, UnicodeError) as exc:
        errors.append(f"release SBOM is invalid: {exc}")

    provenance_path = directory / evidence_names(version)[2]
    try:
        provenance = load_json(provenance_path)
        errors.extend(
            f"provenance: {error}"
            for error in validate_provenance(
                provenance,
                directory,
                version,
                expected_commit_sha,
                expected_source_date_epoch,
                expected_flutter_version,
            )
        )
    except (OSError, ValueError, UnicodeError) as exc:
        errors.append(f"release provenance is invalid: {exc}")


def render_manifest(directory: Path, version: str) -> str:
    return "".join(
        f"{sha256(directory / name)}  {name}\n"
        for name in sorted(payload_names(version))
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("version")
    parser.add_argument(
        "--write-manifest",
        action="store_true",
        help="atomically create or replace the combined SHA256SUMS manifest",
    )
    parser.add_argument(
        "--windows-package-identity",
        default=os.environ.get("WINDOWS_PACKAGE_IDENTITY_NAME", WINDOWS_PACKAGE_IDENTITY),
        help="expected MSIX package identity name",
    )
    parser.add_argument(
        "--commit-sha",
        help="require every desktop package metadata record to name this commit SHA",
    )
    parser.add_argument(
        "--source-date-epoch",
        type=int,
        help="require every desktop package metadata record to name this source epoch",
    )
    parser.add_argument(
        "--flutter-version",
        help="require every desktop package metadata record to name this Flutter version",
    )
    args = parser.parse_args()

    if VERSION_PATTERN.fullmatch(args.version) is None:
        parser.error("version must use semantic version syntax without a leading v")
    if re.fullmatch(r"[A-Za-z0-9.-]{3,50}", args.windows_package_identity) is None:
        parser.error("Windows package identity must be a valid 3-50 character MSIX name")
    if args.commit_sha is not None and re.fullmatch(r"[0-9a-fA-F]{40}", args.commit_sha) is None:
        parser.error("commit SHA must be exactly 40 hexadecimal characters")
    if args.source_date_epoch is not None and args.source_date_epoch < 0:
        parser.error("source date epoch must be non-negative")
    if args.flutter_version is not None and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", args.flutter_version) is None:
        parser.error("Flutter version must be a dotted numeric version")
    if not args.directory.is_dir():
        parser.error(f"release asset directory does not exist: {args.directory}")

    payload = set(payload_names(args.version))
    combined_manifest = manifest_name(args.version)
    allowed_before_write = payload | (
        {combined_manifest}
        if not args.write_manifest or (args.directory / combined_manifest).exists()
        else set()
    )
    errors = require_flat_regular_files(args.directory, allowed_before_write)
    if errors:
        for error in errors:
            print(f"error: {error}", file=sys.stderr)
        return 1

    for name in sorted(payload):
        if name.endswith(".sha256"):
            verify_sidecar(args.directory / name, errors)

    verify_payload_structures(
        args.directory,
        args.version,
        errors,
        args.windows_package_identity,
        expected_commit_sha=args.commit_sha,
        expected_source_date_epoch=args.source_date_epoch,
        expected_flutter_version=args.flutter_version,
    )
    verify_evidence_documents(
        args.directory,
        args.version,
        errors,
        expected_commit_sha=args.commit_sha,
        expected_source_date_epoch=args.source_date_epoch,
        expected_flutter_version=args.flutter_version,
    )

    pkgbuild = args.directory / f"stitcher-{args.version}-linux-x86_64.PKGBUILD"
    pkgbuild_text = pkgbuild.read_text(encoding="utf-8")
    if "SKIP" in pkgbuild_text or "PLACEHOLDER" in pkgbuild_text:
        errors.append("release PKGBUILD contains an unverified source")
    if f"pkgver={args.version}" not in pkgbuild_text:
        errors.append("release PKGBUILD version does not match the release")

    expected_manifest = render_manifest(args.directory, args.version)
    manifest_path = args.directory / combined_manifest
    if args.write_manifest and not errors:
        temporary = manifest_path.with_name(f".{manifest_path.name}.tmp")
        temporary.write_text(expected_manifest, encoding="ascii")
        temporary.replace(manifest_path)
    elif not manifest_path.is_file():
        errors.append(f"combined checksum manifest is missing: {combined_manifest}")
    else:
        try:
            actual_manifest = manifest_path.read_text(encoding="ascii")
        except (OSError, UnicodeError) as exc:
            errors.append(f"cannot read combined checksum manifest: {exc}")
        else:
            if actual_manifest != expected_manifest:
                errors.append(
                    "combined checksum manifest does not match release assets"
                )

    if not errors:
        errors.extend(
            require_flat_regular_files(args.directory, payload | {combined_manifest})
        )
    if errors:
        for error in errors:
            print(f"error: {error}", file=sys.stderr)
        return 1
    print(f"Verified {len(payload) + 1} release assets for {args.version}.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
