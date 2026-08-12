#!/usr/bin/env python3
"""Validate checked-in distribution recipes without building or publishing them."""

from __future__ import annotations

import argparse
import hashlib
import io
import re
import struct
import subprocess
import sys
import tarfile
import tempfile
import xml.etree.ElementTree as ET
import zipfile
from itertools import pairwise
from pathlib import Path

from verify_release_assets import manifest_name, payload_names
from verify_release_version import workspace_version

ROOT = Path(__file__).resolve().parent.parent
CANONICAL_REPOSITORY_URL = "https://github.com/fs10102020/stitcher"
MAX_ANDROID_VERSION_CODE = 2_100_000_000
ANDROID_PACKAGE_ID = "com.stitcher.stitcher"
FLATPAK_APP_ID = "com.crossplatformstitch.Stitcher"
WINDOWS_PACKAGE_IDENTITY = "CrossPlatformStitch.Stitcher"
FLUTTER_PRODUCT_VERSION = re.compile(
    r"(?P<name>(?:0|[1-9][0-9]*)\."
    r"(?:0|[1-9][0-9]*)\."
    r"(?:0|[1-9][0-9]*)"
    r"(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?)"
    r"\+(?P<code>[1-9][0-9]*)"
)


def require(condition: bool, message: str, errors: list[str]) -> None:
    if not condition:
        errors.append(message)


def cargo_repository_url(cargo_toml: str) -> str | None:
    section = re.search(
        r"(?ms)^\[workspace\.package\]\s*$\n(.*?)(?=^\[|\Z)", cargo_toml
    )
    if section is None:
        return None
    match = re.search(r'(?m)^repository\s*=\s*"([^"]+)"\s*$', section.group(1))
    return match.group(1) if match is not None else None


def normalize_repository_url(url: str) -> str:
    if url.startswith("git@github.com:"):
        url = "https://github.com/" + url.removeprefix("git@github.com:")
    return url.removesuffix(".git").removesuffix("/")


def validate_repository_urls(root: Path, errors: list[str]) -> None:
    origin = subprocess.run(
        ["git", "config", "--get", "remote.origin.url"],
        cwd=root,
        text=True,
        capture_output=True,
        check=False,
    )
    if origin.returncode == 0 and origin.stdout.strip():
        require(
            normalize_repository_url(origin.stdout.strip())
            == CANONICAL_REPOSITORY_URL,
            "git origin URL must match the canonical repository",
            errors,
        )

    cargo = root / "Cargo.toml"
    cargo_url = cargo_repository_url(cargo.read_text(encoding="utf-8"))
    require(
        cargo_url == CANONICAL_REPOSITORY_URL,
        "Cargo workspace repository URL must be the canonical current origin",
        errors,
    )

    fdroid = root / "packaging" / "fdroid" / "com.stitcher.stitcher.yml"
    fdroid_text = fdroid.read_text(encoding="utf-8") if fdroid.is_file() else ""
    for key in ("WebSite", "SourceCode", "IssueTracker", "Changelog"):
        match = re.search(rf"(?m)^{key}:\s*(\S+)\s*$", fdroid_text)
        require(
            match is not None and match.group(1) == {
                "WebSite": CANONICAL_REPOSITORY_URL,
                "SourceCode": CANONICAL_REPOSITORY_URL,
                "IssueTracker": f"{CANONICAL_REPOSITORY_URL}/issues",
                "Changelog": f"{CANONICAL_REPOSITORY_URL}/releases",
            }[key],
            f"F-Droid {key} URL has drifted from the canonical repository",
            errors,
        )
    repo_match = re.search(r"(?m)^Repo:\s*(\S+)\s*$", fdroid_text)
    require(
        repo_match is not None and repo_match.group(1) == CANONICAL_REPOSITORY_URL,
        "F-Droid Repo URL has drifted from the canonical repository",
        errors,
    )

    aur = root / "packaging" / "linux" / "aur" / "PKGBUILD"
    aur_text = aur.read_text(encoding="utf-8") if aur.is_file() else ""
    raw_repository_url = CANONICAL_REPOSITORY_URL.replace(
        "https://github.com/", "https://raw.githubusercontent.com/", 1
    )
    require(
        f"url='{CANONICAL_REPOSITORY_URL}'" in aur_text
        and f"{CANONICAL_REPOSITORY_URL}/releases/download/" in aur_text
        and f"{raw_repository_url}/" in aur_text,
        "AUR repository and source URLs have drifted from the canonical repository",
        errors,
    )

    metainfo = root / "packaging" / "linux" / "com.crossplatformstitch.Stitcher.metainfo.xml"
    metainfo_text = metainfo.read_text(encoding="utf-8") if metainfo.is_file() else ""
    require(
        f'<url type="homepage">{CANONICAL_REPOSITORY_URL}</url>' in metainfo_text
        and f'<url type="bugtracker">{CANONICAL_REPOSITORY_URL}/issues</url>'
        in metainfo_text,
        "AppStream repository URLs have drifted from the canonical repository",
        errors,
    )

    installer = root / "packaging" / "windows" / "installer.iss"
    installer_text = installer.read_text(encoding="utf-8") if installer.is_file() else ""
    require(
        f"AppPublisherURL={CANONICAL_REPOSITORY_URL}" in installer_text
        and f"AppSupportURL={CANONICAL_REPOSITORY_URL}/issues" in installer_text,
        "Windows installer URLs have drifted from the canonical repository",
        errors,
    )


def write_zip(path: Path, entries: dict[str, bytes]) -> None:
    with zipfile.ZipFile(path, mode="w", compression=zipfile.ZIP_DEFLATED) as archive:
        for name in sorted(entries):
            archive.writestr(name, entries[name])


def write_release_sidecars(directory: Path, version: str) -> None:
    for name in payload_names(version):
        if not name.endswith(".sha256"):
            continue
        target = directory / name.removesuffix(".sha256")
        (directory / name).write_text(
            f"{hashlib.sha256(target.read_bytes()).hexdigest()}  {target.name}\n",
            encoding="ascii",
        )


def write_combined_manifest(directory: Path, version: str) -> None:
    contents = "".join(
        f"{hashlib.sha256((directory / name).read_bytes()).hexdigest()}  {name}\n"
        for name in sorted(payload_names(version))
    )
    (directory / manifest_name(version)).write_text(contents, encoding="ascii")


def structural_windows_pe(*, signed: bool) -> bytes:
    """Create a small PE32+ fixture with an optional WIN_CERTIFICATE table."""

    pe_offset = 0x80
    optional_offset = pe_offset + 24
    optional_size = 0xF0
    certificate_offset = 0x1000
    certificate_payload = b"\x30\x82structural-pkcs7-fixture"
    certificate_length = 8 + len(certificate_payload)
    certificate_size = (certificate_length + 7) & ~7
    contents = bytearray(8192)
    contents[:2] = b"MZ"
    struct.pack_into("<I", contents, 0x3C, pe_offset)
    contents[pe_offset : pe_offset + 4] = b"PE\0\0"
    struct.pack_into(
        "<HHIIIHH",
        contents,
        pe_offset + 4,
        0x8664,
        0,
        0,
        0,
        0,
        optional_size,
        0x2022,
    )
    struct.pack_into("<H", contents, optional_offset, 0x20B)
    struct.pack_into("<I", contents, optional_offset + 108, 16)
    if signed:
        struct.pack_into(
            "<II",
            contents,
            optional_offset + 112 + 4 * 8,
            certificate_offset,
            certificate_size,
        )
        struct.pack_into(
            "<IHH",
            contents,
            certificate_offset,
            certificate_length,
            0x0200,
            0x0002,
        )
        contents[
            certificate_offset + 8 : certificate_offset + certificate_length
        ] = certificate_payload
    return bytes(contents)


def write_structural_release_fixture(directory: Path, version: str) -> None:
    write_zip(
        directory / f"stitcher-{version}-android-universal.apk",
        {
            "AndroidManifest.xml": b"binary manifest fixture",
            "classes.dex": b"dex fixture",
        },
    )
    write_zip(
        directory / f"stitcher-{version}-android.aab",
        {
            "BundleConfig.pb": b"bundle config fixture",
            "base/manifest/AndroidManifest.xml": b"binary manifest fixture",
        },
    )

    linux_archive = directory / f"stitcher-{version}-linux-x86_64.tar.xz"
    with tarfile.open(linux_archive, mode="w:xz") as archive:
        for name, data, mode in (
            ("CrossPlatformStitch/stitcher", b"ELF GUI fixture", 0o755),
            ("CrossPlatformStitch/stitch-cli", b"ELF CLI fixture", 0o755),
            (
                "CrossPlatformStitch/BUILD-METADATA.txt",
                (
                    "Product: Cross-Platform Stitch\n"
                    f"Version: {version}\n"
                    "Platform: linux-x86_64\n"
                ).encode(),
                0o644,
            ),
            ("CrossPlatformStitch/data/flutter_assets/fixture", b"data", 0o644),
            ("CrossPlatformStitch/lib/libfixture.so", b"ELF library fixture", 0o644),
        ):
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = mode
            info.mtime = 0
            archive.addfile(info, io.BytesIO(data))

    (directory / f"stitcher-{version}-linux-x86_64.PKGBUILD").write_text(
        f"pkgname=stitcher-bin\npkgver={version}\n"
        "sha256sums=('0123456789abcdef0123456789abcdef"
        "0123456789abcdef0123456789abcdef')\n",
        encoding="utf-8",
    )
    appimage = b"\x7fELF\x02\x01\x01\x00AI\x02" + bytes(8192)
    (directory / f"stitcher-{version}-linux-x86_64.AppImage").write_bytes(
        appimage
    )
    flatpak = (
        b"flatpak\x00\x01\x00ref\x00app/com.crossplatformstitch.Stitcher/"
        b"x86_64/stable\x00metadata\x00[Application]\n"
        b"name=com.crossplatformstitch.Stitcher\n" + bytes(8192)
    )
    (directory / f"stitcher-{version}-linux-x86_64.flatpak").write_bytes(
        flatpak
    )

    portable_entries = {
        "CrossPlatformStitch/stitcher.exe": b"MZ" + bytes(1024),
        "CrossPlatformStitch/stitch-cli.exe": b"MZ" + bytes(1024),
        "CrossPlatformStitch/BUILD-METADATA.txt": (
            "Product: Cross-Platform Stitch\n"
            f"Version: {version}\n"
            "Platform: windows-x86_64\n"
        ).encode(),
    }
    write_zip(
        directory / f"stitcher-{version}-windows-x86_64.zip",
        portable_entries,
    )
    (directory / f"stitcher-{version}-windows-x86_64-setup.exe").write_bytes(
        structural_windows_pe(signed=True)
    )

    core = re.split(r"[-+]", version, maxsplit=1)[0]
    revision = "65535" if version == core else "1"
    manifest = f"""<?xml version="1.0" encoding="utf-8"?>
<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"
 xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10"
 xmlns:uap10="http://schemas.microsoft.com/appx/manifest/uap/windows10/10"
 xmlns:rescap="http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities"
 IgnorableNamespaces="uap uap10 rescap">
  <Identity Name="{WINDOWS_PACKAGE_IDENTITY}" Publisher="CN=Fixture"
  Version="{core}.{revision}" ProcessorArchitecture="x64" />
 <Properties><DisplayName>Stitcher</DisplayName><PublisherDisplayName>Fixture</PublisherDisplayName>
  <Description>Fixture</Description><Logo>Assets\\StoreLogo.png</Logo></Properties>
 <Resources><Resource Language="en-us" /></Resources>
 <Dependencies><TargetDeviceFamily Name="Windows.Desktop" MinVersion="10.0.19041.0"
  MaxVersionTested="10.0.26100.0" /></Dependencies>
 <Applications><Application Id="Stitcher" Executable="stitcher.exe"
  uap10:RuntimeBehavior="packagedClassicApp" uap10:TrustLevel="mediumIL">
  <uap:VisualElements DisplayName="Stitcher" Description="Fixture"
   BackgroundColor="transparent" Square44x44Logo="Assets\\Square44x44Logo.png"
   Square150x150Logo="Assets\\Square150x150Logo.png" />
  <Extensions><uap:Extension Category="windows.fileTypeAssociation">
   <uap:FileTypeAssociation Name="images"><uap:SupportedFileTypes>
    <uap:FileType>.png</uap:FileType><uap:FileType>.jpg</uap:FileType>
    <uap:FileType>.jpeg</uap:FileType>
   </uap:SupportedFileTypes></uap:FileTypeAssociation>
  </uap:Extension></Extensions>
 </Application></Applications>
 <Capabilities><rescap:Capability Name="runFullTrust" /></Capabilities>
</Package>
""".encode()
    png = b"\x89PNG\r\n\x1a\n" + bytes(128)
    msix_entries = {
        "[Content_Types].xml": b"<Types xmlns='http://schemas.openxmlformats.org/package/2006/content-types'/>",
        "AppxManifest.xml": manifest,
        "AppxBlockMap.xml": b"<BlockMap xmlns='http://schemas.microsoft.com/appx/2010/blockmap'/>",
        "AppxSignature.p7x": bytes(256),
        "BUILD-METADATA.txt": (
            "Product: Cross-Platform Stitch\n"
            f"Version: {version}\n"
            "Platform: windows-x86_64-msix\n"
        ).encode(),
        "stitcher.exe": b"MZ" + bytes(1024),
        "stitch-cli.exe": b"MZ" + bytes(1024),
        "Assets/StoreLogo.png": png,
        "Assets/Square44x44Logo.png": png,
        "Assets/Square150x150Logo.png": png,
        "Assets/Wide310x150Logo.png": png,
        "Assets/Square310x310Logo.png": png,
    }
    write_zip(
        directory / f"stitcher-{version}-windows-x86_64.msix",
        msix_entries,
    )
    write_release_sidecars(directory, version)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", nargs="?", help="release version to sanity-check")
    args = parser.parse_args()
    errors: list[str] = []

    validate_repository_urls(ROOT, errors)

    linux = ROOT / "packaging" / "linux"
    required_linux = [
        linux / "com.crossplatformstitch.Stitcher.desktop",
        linux / "com.crossplatformstitch.Stitcher.metainfo.xml",
        linux / "com.crossplatformstitch.Stitcher.svg",
        linux / "com.crossplatformstitch.Stitcher.yml",
        linux / "README.md",
        linux / "build_appimage.sh",
        linux / "build_flatpak.sh",
        linux / "aur" / "PKGBUILD",
        linux / "aur" / "render_pkgbuild.py",
    ]
    for path in required_linux:
        require(
            path.is_file(),
            f"missing distribution file: {path.relative_to(ROOT)}",
            errors,
        )

    linux_cmake_path = ROOT / "apps" / "stitcher" / "linux" / "CMakeLists.txt"
    linux_cmake = (
        linux_cmake_path.read_text(encoding="utf-8")
        if linux_cmake_path.is_file()
        else ""
    )
    require(
        'set(APPLICATION_ID "com.crossplatformstitch.Stitcher")' in linux_cmake,
        "Linux GTK application ID must match the desktop and Flatpak ID",
        errors,
    )

    desktop = (
        (linux / "com.crossplatformstitch.Stitcher.desktop").read_text(encoding="utf-8")
        if (linux / "com.crossplatformstitch.Stitcher.desktop").is_file()
        else ""
    )
    for key in (
        "Type=Application",
        "Exec=stitcher %F",
        "Icon=com.crossplatformstitch.Stitcher",
        "MimeType=image/png;image/jpeg;",
    ):
        require(key in desktop, f"desktop entry is missing {key!r}", errors)

    metainfo_path = linux / "com.crossplatformstitch.Stitcher.metainfo.xml"
    if metainfo_path.is_file():
        try:
            root = ET.parse(metainfo_path).getroot()
            require(
                root.findtext("id") == "com.crossplatformstitch.Stitcher",
                "AppStream id is incorrect",
                errors,
            )
            require(
                root.findtext("project_license") == "MIT",
                "AppStream project_license must be MIT",
                errors,
            )
            releases = root.find("releases")
            require(
                releases is not None and bool(releases.findall("release")),
                "AppStream release metadata is missing",
                errors,
            )
        except ET.ParseError as exc:
            errors.append(f"AppStream XML is invalid: {exc}")

    flatpak = (
        (linux / "com.crossplatformstitch.Stitcher.yml").read_text(encoding="utf-8")
        if (linux / "com.crossplatformstitch.Stitcher.yml").is_file()
        else ""
    )
    for key in (
        f"app-id: {FLATPAK_APP_ID}",
        "runtime: org.gnome.Platform",
        'runtime-version: "49"',
        "command: stitcher",
        "--socket=wayland",
        "--socket=fallback-x11",
        "--env=GTK_USE_PORTAL=1",
        "--filesystem=xdg-pictures:ro",
        "path: ../../target/release/stitch-cli",
        "install -Dm755 stitch-cli /app/bin/stitch-cli",
    ):
        require(key in flatpak, f"Flatpak manifest is missing {key!r}", errors)
    for forbidden in ("--filesystem=home", "--filesystem=host"):
        require(
            forbidden not in flatpak,
            f"Flatpak manifest grants overly broad {forbidden!r} access",
            errors,
        )
    linux_notes = (
        (linux / "README.md").read_text(encoding="utf-8")
        if (linux / "README.md").is_file()
        else ""
    )
    require(
        "file chooser portal" in linux_notes.lower(),
        "Linux notes must document portal-based file access",
        errors,
    )
    require(
        "watched folder" in linux_notes.lower(),
        "Linux notes must document watched-folder grants",
        errors,
    )

    appimage = (
        (linux / "build_appimage.sh").read_text(encoding="utf-8")
        if (linux / "build_appimage.sh").is_file()
        else ""
    )
    require(
        appimage.startswith("#!/usr/bin/env bash"),
        "AppImage recipe must be a Bash script",
        errors,
    )
    for key in (
        "LINUXDEPLOY",
        "SOURCE_DATE_EPOCH",
        "com.crossplatformstitch.Stitcher.desktop",
        "BUILD-METADATA.txt",
        "--deploy-deps-only",
        "--output appimage",
        "7f454c4602010100414902",
    ):
        require(key in appimage, f"AppImage recipe is missing {key!r}", errors)

    flatpak_builder_path = linux / "build_flatpak.sh"
    flatpak_builder = (
        flatpak_builder_path.read_text(encoding="utf-8")
        if flatpak_builder_path.is_file()
        else ""
    )
    for key in (
        "flatpak-builder",
        "--override-source-date-epoch",
        "flatpak build-bundle",
        "flatpak build-import-bundle",
        "ostree",
        "SOURCE_DATE_EPOCH",
        "org.gnome.Platform",
        "stitch-cli",
    ):
        require(key in flatpak_builder, f"Flatpak builder is missing {key!r}", errors)
    for script_path in (linux / "build_appimage.sh", flatpak_builder_path):
        if script_path.is_file():
            syntax = subprocess.run(
                ["bash", "-n", str(script_path)],
                cwd=ROOT,
                text=True,
                capture_output=True,
                check=False,
            )
            require(
                syntax.returncode == 0,
                f"{script_path.name} has invalid Bash syntax: {syntax.stderr.strip()}",
                errors,
            )

    aur = (
        (linux / "aur" / "PKGBUILD").read_text(encoding="utf-8")
        if (linux / "aur" / "PKGBUILD").is_file()
        else ""
    )
    for key in (
        "pkgname=stitcher-bin",
        "arch=('x86_64')",
        "license=('MIT')",
        "package()",
        "sha256sums=",
    ):
        require(key in aur, f"AUR PKGBUILD is missing {key!r}", errors)
    require(
        "SKIP" not in aur,
        "AUR PKGBUILD must not bypass source verification with SKIP",
        errors,
    )
    aur_placeholders = (
        "ARCHIVE_SHA256_PLACEHOLDER",
        "DESKTOP_SHA256_PLACEHOLDER",
        "METAINFO_SHA256_PLACEHOLDER",
        "ICON_SHA256_PLACEHOLDER",
    )
    for placeholder in aur_placeholders:
        require(
            aur.count(placeholder) == 1,
            f"AUR template must contain {placeholder!r} exactly once",
            errors,
        )
    renderer = linux / "aur" / "render_pkgbuild.py"
    if renderer.is_file() and aur:
        test_version = args.version or workspace_version(
            (ROOT / "Cargo.toml").read_text(encoding="utf-8")
        )
        if re.fullmatch(r"\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?", test_version):
            with tempfile.TemporaryDirectory(
                prefix="stitcher-aur-validator-"
            ) as temporary:
                temp = Path(temporary)
                archive = temp / f"stitcher-{test_version}-linux-x86_64.tar.xz"
                archive.write_bytes(b"deterministic AUR renderer validation fixture\n")
                digest = hashlib.sha256(archive.read_bytes()).hexdigest()
                Path(f"{archive}.sha256").write_text(
                    f"{digest}  {archive.name}\n", encoding="utf-8"
                )
                rendered = temp / "PKGBUILD"
                result = subprocess.run(
                    [
                        sys.executable,
                        str(renderer),
                        test_version,
                        str(archive),
                        str(rendered),
                    ],
                    cwd=ROOT,
                    text=True,
                    capture_output=True,
                    check=False,
                )
                require(
                    result.returncode == 0,
                    f"AUR renderer failed: {result.stderr.strip()}",
                    errors,
                )
                if rendered.is_file():
                    rendered_text = rendered.read_text(encoding="utf-8")
                    require(
                        "SKIP" not in rendered_text
                        and "PLACEHOLDER" not in rendered_text,
                        "rendered AUR PKGBUILD contains an unverified source",
                        errors,
                    )
                    require(
                        len(
                            re.findall(
                                r"(?<![0-9a-f])[0-9a-f]{64}(?![0-9a-f])", rendered_text
                            )
                        )
                        == 4,
                        "rendered AUR PKGBUILD must contain four SHA-256 sums",
                        errors,
                    )

    windows = ROOT / "packaging" / "windows"
    installer = windows / "installer.iss"
    build_installer = windows / "build_installer.ps1"
    appx_manifest = windows / "AppxManifest.xml.in"
    build_msix = windows / "build_msix.ps1"
    for path in (installer, build_installer, appx_manifest, build_msix):
        require(
            path.is_file(),
            f"missing Windows installer file: {path.relative_to(ROOT)}",
            errors,
        )
    iss = installer.read_text(encoding="utf-8") if installer.is_file() else ""
    for extension in (".png", ".jpg", ".jpeg"):
        require(
            f"Software\\Classes\\{extension}\\OpenWithProgids" in iss
            and 'ValueName: "CrossPlatformStitch.Image"' in iss,
            f"Windows installer lacks {extension} Open With registration",
            errors,
        )
    require(
        "shell\\open\\command" in iss and "stitcher.exe" in iss,
        "Windows installer open command is missing",
        errors,
    )
    ps1 = (
        build_installer.read_text(encoding="utf-8") if build_installer.is_file() else ""
    )
    require(
        "installer.iss" in ps1 and "Get-FileHash" in ps1,
        "Windows installer script must invoke and hash Inno output",
        errors,
    )
    for key in (
        "CertificatePath",
        "CertificatePassword",
        "TimestampUrl",
        "signtool.exe",
        "/tr $TimestampUrl",
        "Get-AuthenticodeSignature",
        "TimeStamperCertificate",
    ):
        require(key in ps1, f"Windows installer signer is missing {key!r}", errors)
    require(
        "unsigned" not in iss.lower() and "unsigned" not in ps1.lower(),
        "Windows installer recipe must not describe or emit an unsigned setup",
        errors,
    )
    appx_text = (
        appx_manifest.read_text(encoding="utf-8") if appx_manifest.is_file() else ""
    )
    for key in (
        "@@IDENTITY_NAME@@",
        "@@PUBLISHER@@",
        "@@PACKAGE_VERSION@@",
        'ProcessorArchitecture="x64"',
        'uap10:RuntimeBehavior="packagedClassicApp"',
        'rescap:Capability Name="runFullTrust"',
        "stitcher.exe",
        ".png",
        ".jpg",
        ".jpeg",
    ):
        require(key in appx_text, f"MSIX manifest template is missing {key!r}", errors)
    if appx_manifest.is_file():
        try:
            ET.parse(appx_manifest)
        except ET.ParseError as exc:
            errors.append(f"MSIX manifest template is invalid XML: {exc}")
    msix_script = build_msix.read_text(encoding="utf-8") if build_msix.is_file() else ""
    for key in (
        "makeappx.exe",
        "signtool.exe",
        "AppxManifest.xml.in",
        "CertificatePath",
        "TimestampUrl",
        "Get-FileHash",
        "AppxSignature.p7x",
        "MakeAppx failed",
    ):
        require(key in msix_script, f"MSIX builder is missing {key!r}", errors)

    fastlane = ROOT / "apps" / "stitcher" / "android" / "fastlane"
    for filename in (
        "Fastfile",
        "README.md",
        "metadata/android/en-US/title.txt",
        "metadata/android/en-US/short_description.txt",
        "metadata/android/en-US/full_description.txt",
    ):
        path = fastlane / filename
        require(
            path.is_file() and path.read_text(encoding="utf-8").strip(),
            f"missing/empty Fastlane metadata: {path.relative_to(ROOT)}",
            errors,
        )
    fastfile = (
        (fastlane / "Fastfile").read_text(encoding="utf-8")
        if (fastlane / "Fastfile").is_file()
        else ""
    )
    forbidden_fastlane_calls = ("upload_to_play_store", "supply", "deliver")
    require(
        "validate_metadata" in fastfile
        and not any(token in fastfile.lower() for token in forbidden_fastlane_calls),
        "Fastfile must remain validation-only",
        errors,
    )

    pubspec_path = ROOT / "apps" / "stitcher" / "pubspec.yaml"
    pubspec_text = (
        pubspec_path.read_text(encoding="utf-8") if pubspec_path.is_file() else ""
    )
    product_version_match = re.search(
        r"(?m)^version:\s*([^\s#]+)\s*(?:#.*)?$", pubspec_text
    )
    flutter_version_name: str | None = None
    flutter_version_code: int | None = None
    if product_version_match is None:
        errors.append("Flutter pubspec is missing its product version")
    else:
        parsed_product_version = FLUTTER_PRODUCT_VERSION.fullmatch(
            product_version_match.group(1)
        )
        if parsed_product_version is None:
            errors.append(
                "Flutter product version must use semantic "
                "version-name+positive-Android-versionCode syntax"
            )
        else:
            flutter_version_name = parsed_product_version.group("name")
            flutter_version_code = int(parsed_product_version.group("code"))
            require(
                flutter_version_code <= MAX_ANDROID_VERSION_CODE,
                "Flutter Android versionCode exceeds the Play Store maximum",
                errors,
            )
            if args.version is not None:
                expected_flutter_name = args.version.split("+", maxsplit=1)[0]
                require(
                    flutter_version_name == expected_flutter_name,
                    "Flutter versionName does not match the requested release",
                    errors,
                )

    android_gradle_path = (
        ROOT / "apps" / "stitcher" / "android" / "app" / "build.gradle.kts"
    )
    android_gradle = (
        android_gradle_path.read_text(encoding="utf-8")
        if android_gradle_path.is_file()
        else ""
    )
    for key in (
        f'applicationId = "{ANDROID_PACKAGE_ID}"',
        "versionCode = flutter.versionCode",
        "versionName = flutter.versionName",
    ):
        require(
            key in android_gradle,
            f"Android app metadata must inherit {key.split(' = ', maxsplit=1)[0]} from Flutter",
            errors,
        )

    fdroid = ROOT / "packaging" / "fdroid" / "com.stitcher.stitcher.yml"
    require(
        fdroid.is_file(),
        f"missing F-Droid metadata: {fdroid.relative_to(ROOT)}",
        errors,
    )
    fdroid_text = fdroid.read_text(encoding="utf-8") if fdroid.is_file() else ""
    for key in (
        "Categories:",
        "License: MIT",
        "SourceCode:",
        "RepoType: git",
        "Repo:",
        "Summary:",
        "Description:",
        "Builds:",
        "versionName:",
        "versionCode:",
        "output: build/app/outputs/flutter-apk/app-release.apk",
        "flutter@3.44.7",
        "rustup@1.28.2",
        "--default-toolchain 1.96.0",
        "flutter pub get --enforce-lockfile",
        "flutter build apk --release",
        "ndk: 28.2.13676358",
        "UpdateCheckMode: Tags",
        "CurrentVersion:",
        "CurrentVersionCode:",
    ):
        require(key in fdroid_text, f"F-Droid metadata is missing {key!r}", errors)
    require(
        "skeleton" not in fdroid_text.lower(),
        "F-Droid metadata must be a runnable recipe, not a skeleton",
        errors,
    )
    require(
        "gradle:\n      - yes" not in fdroid_text,
        "F-Droid Flutter recipe must invoke the pinned Flutter toolchain explicitly",
        errors,
    )
    require(
        (ROOT / "apps" / "stitcher" / "pubspec.lock").is_file(),
        "F-Droid build requires the committed Flutter lockfile",
        errors,
    )
    fdroid_version_names = re.findall(
        r"(?m)^  - versionName:\s*([^\s#]+)\s*$", fdroid_text
    )
    fdroid_version_codes = [
        int(code)
        for code in re.findall(r"(?m)^    versionCode:\s*([0-9]+)\s*$", fdroid_text)
    ]
    require(
        bool(fdroid_version_names)
        and len(fdroid_version_names) == len(fdroid_version_codes),
        "F-Droid Builds entries must pair every versionName with one versionCode",
        errors,
    )
    if fdroid_version_codes:
        require(
            all(0 < code <= MAX_ANDROID_VERSION_CODE for code in fdroid_version_codes),
            "F-Droid versionCodes must be positive Android version codes",
            errors,
        )
        require(
            all(earlier < later for earlier, later in pairwise(fdroid_version_codes)),
            "F-Droid Builds versionCodes must increase monotonically",
            errors,
        )

    current_version_match = re.search(
        r"(?m)^CurrentVersion:\s*([^\s#]+)\s*$", fdroid_text
    )
    current_code_match = re.search(
        r"(?m)^CurrentVersionCode:\s*([0-9]+)\s*$", fdroid_text
    )
    current_version = current_version_match.group(1) if current_version_match else None
    current_code = int(current_code_match.group(1)) if current_code_match else None
    if flutter_version_name is not None and flutter_version_code is not None:
        require(
            bool(fdroid_version_names)
            and fdroid_version_names[-1] == flutter_version_name,
            "latest F-Droid build versionName must match the Flutter pubspec",
            errors,
        )
        require(
            bool(fdroid_version_codes)
            and fdroid_version_codes[-1] == flutter_version_code,
            "latest F-Droid build versionCode must match the Flutter pubspec build",
            errors,
        )
        require(
            current_version == flutter_version_name,
            "F-Droid CurrentVersion must match the Flutter pubspec",
            errors,
        )
        require(
            current_code == flutter_version_code,
            "F-Droid CurrentVersionCode must match the Flutter pubspec build",
            errors,
        )

    packaging = ROOT / "packaging"
    release_scripts = (
        packaging / "verify_release_assets.py",
        packaging / "publish_github_release.sh",
    )
    for path in release_scripts:
        require(
            path.is_file(),
            f"missing release publication helper: {path.relative_to(ROOT)}",
            errors,
        )
    for path in release_scripts[:1]:
        if path.is_file():
            try:
                compile(path.read_text(encoding="utf-8"), str(path), "exec")
            except SyntaxError as exc:
                errors.append(f"invalid Python release helper {path.name}: {exc}")
    publisher_script = release_scripts[1]
    publisher_text = (
        publisher_script.read_text(encoding="utf-8")
        if publisher_script.is_file()
        else ""
    )
    for token in (
        "--draft",
        "--verify-tag",
        "verify_remote_bytes",
        "verify_release_assets.py",
        "--draft=false",
    ):
        require(
            token in publisher_text,
            f"GitHub Release publisher is missing {token!r}",
            errors,
        )
    if publisher_script.is_file():
        syntax = subprocess.run(
            ["bash", "-n", str(publisher_script)],
            cwd=ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        require(
            syntax.returncode == 0,
            f"GitHub Release publisher has invalid Bash syntax: {syntax.stderr.strip()}",
            errors,
        )

    workflows = ROOT / ".github" / "workflows"
    release_workflow = workflows / "release.yml"
    release_tokens = (
        "name: Release",
        "tags:",
        "v*",
        "contents: read",
        "packaging/verify_signed_tag.sh",
        "packaging/verify_release_version.py",
        "packaging/validate_distribution.py",
        "jobs:",
        "verify:",
        "android:",
        "linux:",
        "windows:",
        "publish:",
        "needs: [android, linux, windows]",
        "stitcher-${{ steps.release_metadata.outputs.release_version }}-android",
        "android-universal.apk.sha256",
        "android.aab.sha256",
        "ANDROID_RELEASE_CERT_SHA256",
        "stitcher-${{ steps.release_metadata.outputs.release_version }}-linux-x86_64",
        "linux-x86_64.tar.xz.sha256",
        "linux-x86_64.PKGBUILD",
        "linux-x86_64.AppImage.sha256",
        "linux-x86_64.flatpak.sha256",
        "packaging/linux/build_appimage.sh",
        "packaging/linux/build_flatpak.sh",
        "LINUXDEPLOY_SHA256",
        "flatpak build-import-bundle",
        "stitcher-${{ steps.release_metadata.outputs.release_version }}-windows-x86_64",
        "windows-x86_64.zip.sha256",
        "windows-x86_64-setup.exe.sha256",
        "windows-x86_64.msix.sha256",
        "packaging/windows/build_installer.ps1",
        "packaging/windows/build_msix.ps1",
        "WINDOWS_SIGNING_PFX_BASE64",
        "WINDOWS_PACKAGE_IDENTITY_NAME",
        "WINDOWS_SIGNING_CERT_THUMBPRINT",
        "actions/upload-artifact",
        "if-no-files-found: error",
        "retention-days: 30",
        "actions/download-artifact",
        "packaging/verify_release_assets.py",
        "apksigner",
        "jarsigner -verify -strict",
        "osslsigncode verify",
        "windows-x86_64-setup.exe",
        "--appimage-extract",
        "packaging/publish_github_release.sh",
        "cancel-in-progress: false",
        "Quality gates",
        "gh run list",
        "actions: read",
        "steps.release_metadata.outputs.release_version",
        "WINDOWS_SIGNING_MODE=ephemeral-dry-run",
        "EXPECTED_WINDOWS_SIGNING_MODE",
        "--windows-package-identity",
        "toolchain: ${{ env.RUST_VERSION }}",
        "innosetup --version=6.7.1 --exact",
    )
    require(
        release_workflow.is_file(),
        f"missing consolidated release workflow: {release_workflow.relative_to(ROOT)}",
        errors,
    )
    release_text = (
        release_workflow.read_text(encoding="utf-8")
        if release_workflow.is_file()
        else ""
    )
    for token in release_tokens:
        require(
            token in release_text,
            f"release.yml is missing release safety token {token!r}",
            errors,
        )
    for forbidden in (
        "gh release create",
        "softprops/action-gh-release",
        "ncipollo/release-action",
        "workflow_run:",
        "find_release_runs.py",
    ):
        require(
            forbidden not in release_text,
            f"release.yml must not use legacy mechanism {forbidden!r}",
            errors,
        )
    # The workflow header must stay read-only; only the publish job may
    # request contents: write so it can create the GitHub Release.
    release_header = release_text.split("jobs:", maxsplit=1)[0]
    require(
        "permissions:" in release_header
        and "contents: read" in release_header
        and "contents: write" not in release_header,
        "release.yml must keep workflow-level permissions read-only",
        errors,
    )
    require(
        "\n    permissions:\n      actions: read\n      contents: write\n" in release_text,
        "release.yml publish job must declare job-scoped actions: read and contents: write",
        errors,
    )
    # Every artifact the publish job downloads must have been uploaded under
    # the exact same name by one of the platform builds.
    artifact_upload: set[str] = set()
    artifact_download: set[str] = set()
    artifact_kind: str | None = None
    upload_pins: set[str] = set()
    download_pins: set[str] = set()
    for line in release_text.splitlines():
        stripped = line.strip()
        if stripped.startswith("uses: actions/upload-artifact@"):
            upload_pins.add(stripped.rsplit("@", maxsplit=1)[1].split()[0])
            artifact_kind = "upload"
        elif stripped.startswith("uses: actions/download-artifact@"):
            download_pins.add(stripped.rsplit("@", maxsplit=1)[1].split()[0])
            artifact_kind = "download"
        elif stripped.startswith("name: stitcher-") and artifact_kind is not None:
            artifact_target = (
                artifact_upload if artifact_kind == "upload" else artifact_download
            )
            artifact_target.add(stripped.removeprefix("name: "))
    require(
        bool(artifact_download)
        and artifact_download <= artifact_upload,
        "every download-artifact name must exactly match an upload-artifact name",
        errors,
    )
    require(
        bool(upload_pins)
        and bool(download_pins)
        and not upload_pins.intersection(download_pins),
        "upload-artifact and download-artifact must use distinct pinned commits",
        errors,
    )
    for obsolete in (
        "android.yml",
        "linux.yml",
        "windows.yml",
        "publish-release.yml",
    ):
        require(
            not (workflows / obsolete).is_file(),
            f"obsolete workflow {obsolete} must be removed",
            errors,
        )

    # Every third-party action must be pinned by full commit SHA so the
    # release pipeline cannot be re-pointed by a mutable tag.
    pinned = re.compile(r"uses:\s*[^@\s]+@[0-9a-f]{40}(?:\s+#.*)?$")
    for workflow in workflows.iterdir():
        if workflow.suffix != ".yml":
            continue
        text = workflow.read_text(encoding="utf-8")
        for index, line in enumerate(text.splitlines(), start=1):
            stripped = line.strip()
            if not stripped.startswith("uses:"):
                continue
            require(
                pinned.match(stripped),
                f"{workflow.name}:{index} must pin the action by commit SHA: {stripped}",
                errors,
            )

    signer_allowlist = packaging / "signing-keys" / "RELEASE_SIGNERS"
    require(
        signer_allowlist.is_file(),
        f"missing release signer allowlist: {signer_allowlist.relative_to(ROOT)}",
        errors,
    )
    signer_entries = [
        line.split("#", maxsplit=1)[0].strip()
        for line in signer_allowlist.read_text(encoding="utf-8").splitlines()
        if line.split("#", maxsplit=1)[0].strip()
    ]
    require(
        bool(signer_entries)
        and all(
            re.fullmatch(
                r"email:[^\s@]+@[^\s@]+|fingerprint:[0-9A-Fa-f]{40}(?:[0-9A-Fa-f]{24})?",
                entry,
            )
            for entry in signer_entries
        ),
        "the release signer allowlist must contain exact email or full fingerprint entries",
        errors,
    )

    checks_workflow = workflows / "checks.yml"
    checks_text = (
        checks_workflow.read_text(encoding="utf-8")
        if checks_workflow.is_file()
        else ""
    )
    for package_tests in (
        "flutter test ../../packages/stitcher_android/test",
        "flutter test ../../packages/stitcher_desktop/test",
    ):
        require(
            package_tests in checks_text,
            f"quality workflow does not run local package tests: {package_tests}",
            errors,
        )
    for release_control_test in (
        "python3 packaging/validate_distribution.py",
        "python3 -m unittest discover -s packaging/tests",
        "bash packaging/tests/verify_signed_tag_test.sh",
    ):
        require(
            release_control_test in checks_text,
            f"quality workflow does not run release-control check: {release_control_test}",
            errors,
        )

    release_validator = packaging / "verify_release_assets.py"
    current_workspace_version = workspace_version(
        (ROOT / "Cargo.toml").read_text(encoding="utf-8")
    )
    fixture_version = (
        args.version
        if args.version is not None
        and re.fullmatch(r"\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?", args.version)
        else current_workspace_version
    )
    if release_validator.is_file():
        with tempfile.TemporaryDirectory(
            prefix="stitcher-release-validator-"
        ) as temporary:
            fixture = Path(temporary)
            write_structural_release_fixture(fixture, fixture_version)
            create_manifest = subprocess.run(
                [
                    sys.executable,
                    str(release_validator),
                    str(fixture),
                    fixture_version,
                    "--write-manifest",
                ],
                cwd=ROOT,
                text=True,
                capture_output=True,
                check=False,
            )
            require(
                create_manifest.returncode == 0,
                "release asset validator rejected a complete fixture: "
                + create_manifest.stderr.strip(),
                errors,
            )
            verify_manifest = subprocess.run(
                [sys.executable, str(release_validator), str(fixture), fixture_version],
                cwd=ROOT,
                text=True,
                capture_output=True,
                check=False,
            )
            require(
                verify_manifest.returncode == 0,
                "release asset validator could not reverify its manifest: "
                + verify_manifest.stderr.strip(),
                errors,
            )
            tamper_targets = (
                f"stitcher-{fixture_version}-android-universal.apk",
                f"stitcher-{fixture_version}-linux-x86_64.AppImage",
                f"stitcher-{fixture_version}-linux-x86_64.flatpak",
                f"stitcher-{fixture_version}-windows-x86_64-setup.exe",
                f"stitcher-{fixture_version}-windows-x86_64.msix",
            )
            for name in tamper_targets:
                target = fixture / name
                original = target.read_bytes()
                target.write_bytes(original + b"tamper\n")
                reject_tamper = subprocess.run(
                    [
                        sys.executable,
                        str(release_validator),
                        str(fixture),
                        fixture_version,
                    ],
                    cwd=ROOT,
                    text=True,
                    capture_output=True,
                    check=False,
                )
                require(
                    reject_tamper.returncode != 0,
                    f"release asset validator accepted a checksum mismatch in {name}",
                    errors,
                )
                target.write_bytes(original)

            installer = (
                fixture
                / f"stitcher-{fixture_version}-windows-x86_64-setup.exe"
            )
            signed_installer = installer.read_bytes()
            installer.write_bytes(structural_windows_pe(signed=False))
            write_release_sidecars(fixture, fixture_version)
            write_combined_manifest(fixture, fixture_version)
            reject_unsigned_installer = subprocess.run(
                [sys.executable, str(release_validator), str(fixture), fixture_version],
                cwd=ROOT,
                text=True,
                capture_output=True,
                check=False,
            )
            require(
                reject_unsigned_installer.returncode != 0
                and "no embedded Authenticode certificate"
                in reject_unsigned_installer.stderr,
                "release asset validator accepted an unsigned Windows setup",
                errors,
            )
            installer.write_bytes(signed_installer)
            write_release_sidecars(fixture, fixture_version)
            write_combined_manifest(fixture, fixture_version)

            structural_targets = (
                (
                    f"stitcher-{fixture_version}-linux-x86_64.AppImage",
                    "AppImage",
                ),
                (
                    f"stitcher-{fixture_version}-linux-x86_64.flatpak",
                    "Flatpak bundle",
                ),
                (
                    f"stitcher-{fixture_version}-windows-x86_64.msix",
                    "MSIX package",
                ),
            )
            for name, expected_error in structural_targets:
                target = fixture / name
                original = target.read_bytes()
                target.write_bytes(b"structurally invalid fixture\n" + bytes(8192))
                write_release_sidecars(fixture, fixture_version)
                write_combined_manifest(fixture, fixture_version)
                reject_structure = subprocess.run(
                    [
                        sys.executable,
                        str(release_validator),
                        str(fixture),
                        fixture_version,
                    ],
                    cwd=ROOT,
                    text=True,
                    capture_output=True,
                    check=False,
                )
                require(
                    reject_structure.returncode != 0
                    and expected_error in reject_structure.stderr,
                    f"release validator accepted checksum-valid malformed {name}",
                    errors,
                )
                target.write_bytes(original)
                write_release_sidecars(fixture, fixture_version)
                write_combined_manifest(fixture, fixture_version)

            final_verification = subprocess.run(
                [sys.executable, str(release_validator), str(fixture), fixture_version],
                cwd=ROOT,
                text=True,
                capture_output=True,
                check=False,
            )
            require(
                final_verification.returncode == 0,
                "release asset validator fixture did not recover after tamper tests: "
                + final_verification.stderr.strip(),
                errors,
            )

    if args.version is not None:
        require(
            bool(re.fullmatch(r"\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?", args.version)),
            f"release version is not semver: {args.version}",
            errors,
        )

    if errors:
        for error in errors:
            print(f"error: {error}", file=sys.stderr)
        return 1
    print("Distribution recipes and store metadata are valid.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
