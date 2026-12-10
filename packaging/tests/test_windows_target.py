import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

PACKAGING = Path(__file__).resolve().parents[1]
ROOT = PACKAGING.parent
WINDOWS_RUNNER_DIR = ROOT / "apps" / "stitcher" / "windows" / "runner"
RUST_BUILDER_WINDOWS_DIR = ROOT / "apps" / "stitcher" / "rust_builder" / "windows"
PACKAGING_WINDOWS_DIR = PACKAGING / "windows"
IMAGE_EXTENSIONS = (".png", ".jpg", ".jpeg", ".webp", ".avif", ".heic", ".heif")


class WindowsTargetTests(unittest.TestCase):
    def test_runner_cmake_and_rust_builder_cmake(self) -> None:
        runner_cmake = (WINDOWS_RUNNER_DIR / "CMakeLists.txt").read_text(encoding="utf-8")
        for token in (
            "cmake_minimum_required(VERSION 3.14)",
            "add_executable(${BINARY_NAME} WIN32",
            '"main.cpp"',
            '"Runner.rc"',
            '"runner.exe.manifest"',
            '"NOMINMAX"',
            '"dwmapi.lib"',
            "add_dependencies(${BINARY_NAME} flutter_assemble)",
        ):
            self.assertIn(token, runner_cmake)

        bridge_cmake = (RUST_BUILDER_WINDOWS_DIR / "CMakeLists.txt").read_text(
            encoding="utf-8"
        )
        for token in (
            'set(PROJECT_NAME "stitch_bridge")',
            'include("../cargokit/cmake/cargokit.cmake")',
            "apply_cargokit(${PROJECT_NAME}",
            "crates/stitch_bridge",
            "stitch_bridge_bundled_libraries",
        ):
            self.assertIn(token, bridge_cmake)

    def test_runner_manifest_and_rc_resources(self) -> None:
        manifest_path = WINDOWS_RUNNER_DIR / "runner.exe.manifest"
        manifest_root = ET.parse(manifest_path).getroot()
        self.assertTrue(manifest_root.tag.endswith("assembly"))
        manifest_text = manifest_path.read_text(encoding="utf-8")
        self.assertIn("PerMonitorV2", manifest_text)
        self.assertIn("{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}", manifest_text)

        runner_rc = (WINDOWS_RUNNER_DIR / "Runner.rc").read_text(encoding="utf-8")
        for token in (
            "#pragma code_page(65001)",
            "IDI_APP_ICON",
            "resources\\\\app_icon.ico",
            "VS_VERSION_INFO VERSIONINFO",
            "FLUTTER_VERSION",
            '"OriginalFilename", "stitcher.exe"',
        ):
            self.assertIn(token, runner_rc)
        self.assertNotIn("com.example", runner_rc)

        icon_path = WINDOWS_RUNNER_DIR / "resources" / "app_icon.ico"
        self.assertTrue(icon_path.is_file(), f"Missing Windows app icon: {icon_path}")
        self.assertEqual(icon_path.read_bytes()[:4], b"\x00\x00\x01\x00")

    def test_windows_packaging_recipes_and_manifest_template(self) -> None:
        appx_path = PACKAGING_WINDOWS_DIR / "AppxManifest.xml.in"
        appx_root = ET.parse(appx_path).getroot()
        self.assertTrue(appx_root.tag.endswith("Package"))
        appx_text = appx_path.read_text(encoding="utf-8")
        for token in (
            "@@IDENTITY_NAME@@",
            "@@PUBLISHER@@",
            "@@PACKAGE_VERSION@@",
            "@@PUBLISHER_DISPLAY_NAME@@",
            'ProcessorArchitecture="x64"',
            'Executable="stitcher.exe"',
            'uap10:RuntimeBehavior="packagedClassicApp"',
            'rescap:Capability Name="runFullTrust"',
            *IMAGE_EXTENSIONS,
        ):
            self.assertIn(token, appx_text)

        iss_text = (PACKAGING_WINDOWS_DIR / "installer.iss").read_text(encoding="utf-8")
        for token in (
            "AppName=Cross-Platform Stitch",
            "ArchitecturesAllowed=x64compatible",
            "PrivilegesRequired=lowest",
            "OutputBaseFilename=stitcher-{#AppVersion}-windows-x86_64-setup",
            'ValueName: "CrossPlatformStitch.Image"',
            'shell\\open\\command',
            "stitcher.exe",
        ):
            self.assertIn(token, iss_text)
        for ext in IMAGE_EXTENSIONS:
            self.assertIn(f"Software\\Classes\\{ext}\\OpenWithProgids", iss_text)
        self.assertNotIn("unsigned", iss_text.lower())

        bundle_ps1 = (PACKAGING_WINDOWS_DIR / "package_bundle.ps1").read_text(
            encoding="utf-8"
        )
        for token in (
            'Join-Path $stageRoot "CrossPlatformStitch"',
            "stitcher.exe",
            "stitch-cli.exe",
            "LICENSE",
            "BUILD-METADATA.txt",
            "Get-Command tar.exe",
            "--format zip",
            "Get-FileHash",
        ):
            self.assertIn(token, bundle_ps1)


if __name__ == "__main__":
    unittest.main()
