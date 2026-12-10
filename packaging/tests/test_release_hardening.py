import sys
import os
import shutil
import subprocess
import tempfile
import unittest
import warnings
import zipfile
from pathlib import Path

PACKAGING = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PACKAGING))

from verify_release_assets import (
    archive_name_is_safe,
    inspect_zip,
    verify_build_metadata,
    verify_sidecar,
)
from verify_release_version import (
    consistency_mismatches,
    store_version_code_mismatches,
)


class ReleaseHardeningTests(unittest.TestCase):
    def test_windows_timestamp_policy_rejects_http_and_has_no_insecure_fallback(self) -> None:
        scripts = (
            PACKAGING / "windows" / "build_installer.ps1",
            PACKAGING / "windows" / "build_msix.ps1",
        )
        for script in scripts:
            source = script.read_text(encoding="utf-8")
            self.assertIn(
                '[string]$TimestampUrl = "https://timestamp.sectigo.com"',
                source,
            )
            self.assertIn("if ($TimestampUrl -notmatch '^https://')", source)
            self.assertNotIn("TimestampUrl must use HTTP(S)", source)
            self.assertNotIn("timestamp.digicert.com", source)

        workflows = (
            Path(__file__).resolve().parents[2] / ".github" / "workflows" / "release.yml",
            Path(__file__).resolve().parents[2] / ".github" / "workflows" / "checks.yml",
        )
        for workflow in workflows:
            source = workflow.read_text(encoding="utf-8")
            self.assertNotIn("http://timestamp.digicert.com", source)
            self.assertNotIn("https://timestamp.digicert.com", source)
        release = workflows[0].read_text(encoding="utf-8")
        checks = workflows[1].read_text(encoding="utf-8")
        self.assertEqual(release.count('$timestampUrl = "https://timestamp.sectigo.com"'), 2)
        self.assertEqual(checks.count('-TimestampUrl "https://timestamp.sectigo.com"'), 2)

    def test_linux_bundle_gate_requires_release_compatible_cli_and_packages_it(self) -> None:
        script = PACKAGING / "linux" / "package_bundle.sh"
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bundle = root / "bundle"
            (bundle / "data").mkdir(parents=True)
            (bundle / "lib").mkdir()
            gui = bundle / "stitcher"
            gui.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            gui.chmod(0o755)
            cli = root / "stitch-cli"
            cli.write_text("#!/bin/sh\nprintf '%s\\n' help\n", encoding="utf-8")
            cli.chmod(0o755)
            output = root / "out"
            environment = {
                **os.environ,
                "STITCHER_GIT_SHA": "a" * 40,
                "STITCHER_FLUTTER_VERSION": "3.44.7",
            }
            compiler = shutil.which("cc")
            if compiler is not None:
                debug_source = root / "debug.c"
                debug_source.write_text("int main(void) { return 0; }\n", encoding="ascii")
                debug_cli = root / "debug-cli"
                subprocess.run(
                    [compiler, "-g", str(debug_source), "-o", str(debug_cli)],
                    check=True,
                )
                debug_result = subprocess.run(
                    [
                        "bash",
                        str(script),
                        str(bundle),
                        str(debug_cli),
                        str(output),
                        "1.2.3",
                        "x86_64",
                        "0",
                    ],
                    check=False,
                    capture_output=True,
                    text=True,
                    env=environment,
                )
                self.assertNotEqual(debug_result.returncode, 0)
                self.assertIn("debug information", debug_result.stderr)
            result = subprocess.run(
                [
                    "bash",
                    str(script),
                    str(bundle),
                    str(cli),
                    str(output),
                    "1.2.3",
                    "x86_64",
                    "0",
                ],
                check=False,
                capture_output=True,
                text=True,
                env=environment,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            archive = output / "stitcher-1.2.3-linux-x86_64.tar.xz"
            self.assertTrue(archive.is_file())
            self.assertIn("CrossPlatformStitch/stitch-cli", subprocess.run(
                ["tar", "--list", "--xz", "--file", str(archive)],
                check=True,
                capture_output=True,
                text=True,
            ).stdout)

    def test_consistency_checks_packages_and_distribution(self) -> None:
        mismatches = consistency_mismatches(
            "1.2.3",
            "1.2.3",
            {"packages/example/pubspec.yaml": "1.2.4"},
            {"packaging/fdroid/current": "1.2.3"},
        )
        self.assertEqual(mismatches, ["packages/example/pubspec.yaml=1.2.4"])

        mismatches = consistency_mismatches(
            "1.2.3",
            "1.2.3",
            {},
            {"packaging/fdroid/current": "1.2.4"},
        )
        self.assertEqual(mismatches, ["packaging/fdroid/current=1.2.4"])

        with tempfile.TemporaryDirectory() as temporary:
            fake_root = Path(temporary)
            store = fake_root / "packaging" / "store" / "STORE_METADATA.json"
            store.parent.mkdir(parents=True)
            store.write_text('{"release":{"version":"1.2.3","androidVersionCode":2}}\n', encoding="utf-8")
            changelog = (
                fake_root
                / "apps"
                / "stitcher"
                / "android"
                / "fastlane"
                / "metadata"
                / "android"
                / "en-US"
                / "changelogs"
                / "2.txt"
            )
            changelog.parent.mkdir(parents=True)
            changelog.write_text("Release notes.\n", encoding="utf-8")
            self.assertEqual(store_version_code_mismatches(fake_root, 2), [])
            drifted = store_version_code_mismatches(fake_root, 3)
            self.assertEqual(len(drifted), 2)
            self.assertTrue(any("androidVersionCode" in item for item in drifted))
            self.assertTrue(any("3.txt" in item for item in drifted))

    def test_build_metadata_rejects_internal_version_drift(self) -> None:
        errors: list[str] = []
        verify_build_metadata(
            (
                b"Product: Cross-Platform Stitch\nVersion: 1.2.4\n"
                b"Platform: linux-x86_64\n"
                b"Privacy-Policy: https://github.com/fs10102020/stitcher/blob/main/PRIVACY.md\n"
                b"Checksum-Manifest: https://github.com/fs10102020/stitcher/releases/download/v1.2.3/stitcher-1.2.3-SHA256SUMS.txt\n"
                b"SBOM: https://github.com/fs10102020/stitcher/releases/download/v1.2.3/stitcher-1.2.3-sbom.cdx.json\n"
                b"Provenance: https://github.com/fs10102020/stitcher/releases/download/v1.2.3/stitcher-1.2.3-provenance.json\n"
            ),
            "1.2.3",
            "linux-x86_64",
            errors,
            "fixture",
        )
        self.assertEqual(len(errors), 1)
        self.assertIn("Version='1.2.4'", errors[0])

    def test_build_metadata_can_require_commit_epoch_and_flutter_identity(self) -> None:
        metadata = (
            "Product: Cross-Platform Stitch\n"
            "Version: 1.2.3\n"
            "Commit: " + "a" * 40 + "\n"
            "Platform: linux-x86_64\n"
            "Source-Date-Epoch: 1700000000\n"
            "Flutter: 3.44.7\n"
            "Privacy-Policy: https://github.com/fs10102020/stitcher/blob/main/PRIVACY.md\n"
            "Checksum-Manifest: https://github.com/fs10102020/stitcher/releases/download/v1.2.3/stitcher-1.2.3-SHA256SUMS.txt\n"
            "SBOM: https://github.com/fs10102020/stitcher/releases/download/v1.2.3/stitcher-1.2.3-sbom.cdx.json\n"
            "Provenance: https://github.com/fs10102020/stitcher/releases/download/v1.2.3/stitcher-1.2.3-provenance.json\n"
        ).encode()
        errors: list[str] = []
        verify_build_metadata(
            metadata,
            "1.2.3",
            "linux-x86_64",
            errors,
            "fixture",
            expected_commit_sha="a" * 40,
            expected_source_date_epoch=1700000000,
            expected_flutter_version="3.44.7",
        )
        self.assertEqual(errors, [])

        errors = []
        verify_build_metadata(
            metadata.replace(b"Flutter: 3.44.7", b"Flutter: 3.44.6"),
            "1.2.3",
            "linux-x86_64",
            errors,
            "fixture",
            expected_commit_sha="a" * 40,
            expected_source_date_epoch=1700000000,
            expected_flutter_version="3.44.7",
        )
        self.assertTrue(any("Flutter='3.44.6'" in error for error in errors))

    def test_asset_validation_rejects_bad_sidecars_and_unsafe_archives(self) -> None:
        self.assertTrue(archive_name_is_safe("CrossPlatformStitch/stitcher"))
        self.assertFalse(archive_name_is_safe("../outside"))
        self.assertFalse(archive_name_is_safe("C:\\outside"))

        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            payload = directory / "payload.bin"
            payload.write_bytes(b"payload")
            sidecar = directory / "payload.bin.sha256"
            sidecar.write_text("0" * 64 + "  payload.bin\n", encoding="ascii")
            errors: list[str] = []
            verify_sidecar(sidecar, errors)
            self.assertEqual(errors, ["SHA-256 mismatch for payload.bin"])

            archive = directory / "package.zip"
            with warnings.catch_warnings():
                warnings.simplefilter("ignore", UserWarning)
                with zipfile.ZipFile(archive, "w") as output:
                    output.writestr("safe.txt", "ok")
                    output.writestr("../escape.txt", "bad")
                    output.writestr("safe.txt", "duplicate")
            errors = []
            selected = inspect_zip(
                archive,
                {"safe.txt", "missing.txt"},
                errors,
                "test package",
            )
            self.assertIn("safe.txt", selected)
            self.assertTrue(any("duplicate" in error for error in errors))
            self.assertTrue(any("unsafe paths" in error for error in errors))
            self.assertTrue(any("missing required entries" in error for error in errors))


if __name__ == "__main__":
    unittest.main()
