import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

PACKAGING = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PACKAGING))

from artifact_content_policy import (  # noqa: E402
    path_violation,
    validate_tree_content,
    validate_zip_content,
)


class ArtifactContentPolicyTests(unittest.TestCase):
    def test_rejects_forbidden_names_without_rejecting_normal_libraries(self) -> None:
        self.assertIn("FFmpeg", path_violation("usr/lib/libffmpeg.so") or "")
        self.assertIn("symbols", path_violation("symbols/app.pdb") or "")
        self.assertIsNone(path_violation("usr/lib/libflutter_linux_gtk.so"))

    def test_zip_policy_rejects_extra_executable_and_private_key(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            archive_path = Path(directory) / "package.zip"
            with zipfile.ZipFile(archive_path, "w") as archive:
                archive.writestr("stitcher.exe", b"MZ\x90\x00allowed")
                archive.writestr("rogue.exe", b"MZ\x90\x00undeclared")
                archive.writestr("hidden_pe_blob", b"MZ\x90\x00extensionless-pe")
                archive.writestr("signing.pem", b"-----BEGIN PRIVATE KEY-----")
            errors: list[str] = []
            validate_zip_content(
                archive_path,
                errors,
                "test package",
                allowed_executables=("stitcher.exe",),
                shared_library_prefixes=("",),
            )
            self.assertTrue(any("rogue.exe" in error and "undeclared executable" in error for error in errors))
            self.assertTrue(any("hidden_pe_blob" in error and "undeclared executable" in error for error in errors))
            self.assertTrue(any("signing/key material" in error for error in errors))

    def test_ui_ffmpeg_strings_are_allowed_while_shared_library_markers_fail(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            archive_path = Path(directory) / "release.zip"
            with zipfile.ZipFile(archive_path, "w") as archive:
                archive.writestr(
                    "lib/libapp.so",
                    b"\x7fELF\x02\x01Desktop video import requires FFmpeg and FFprobe.",
                )
            errors: list[str] = []
            validate_zip_content(
                archive_path,
                errors,
                "release zip",
                allowed_executables=(),
                shared_library_prefixes=("lib",),
            )
            self.assertEqual(errors, [])

            bundled_path = Path(directory) / "bundled.zip"
            with zipfile.ZipFile(bundled_path, "w") as archive:
                archive.writestr("lib/libapp.so", b"\x7fELF\x02\x01needed libavcodec.so.61")
            errors = []
            validate_zip_content(
                bundled_path,
                errors,
                "bundled zip",
                allowed_executables=(),
                shared_library_prefixes=("lib",),
            )
            self.assertTrue(any("bundled FFmpeg" in error for error in errors))

    def test_extracted_tree_allows_safe_relative_symlinks_and_rejects_unsafe_ones(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            outside = base / "outside.txt"
            outside.write_text("secret", encoding="utf-8")

            root = base / "squashfs-root"
            (root / "usr" / "share" / "icons").mkdir(parents=True)
            (root / "usr" / "lib").mkdir(parents=True)
            (root / "AppRun").write_text("#!/bin/sh\n", encoding="utf-8")
            (root / "AppRun").chmod(0o755)
            (root / "usr" / "share" / "icons" / "app.svg").write_text("<svg/>", encoding="utf-8")
            (root / "usr" / "lib" / "libfoo.so.1.0").write_bytes(b"\x7fELF\x02\x01lib")
            # Safe relative in-tree symlinks (as emitted by linuxdeploy / AppImage).
            (root / ".DirIcon").symlink_to("usr/share/icons/app.svg")
            (root / "usr" / "lib" / "libfoo.so.1").symlink_to("libfoo.so.1.0")
            errors: list[str] = []
            validate_tree_content(
                root,
                errors,
                "tree",
                allowed_executables=("AppRun",),
                shared_library_prefixes=("usr/lib",),
            )
            self.assertEqual(errors, [])

            # Cache material, absolute symlinks, and escaping relative symlinks must fail.
            (root / "cache").mkdir()
            (root / "cache" / "ignored.so").write_bytes(b"so")
            (root / "abs-link").symlink_to(root / "AppRun")
            (root / "escape-link").symlink_to("../outside.txt")
            (root / "cache-link").symlink_to("cache/ignored.so")
            errors = []
            validate_tree_content(
                root,
                errors,
                "tree",
                allowed_executables=("AppRun",),
                shared_library_prefixes=("usr/lib",),
            )
            self.assertTrue(any("build/cache material" in error for error in errors))
            self.assertTrue(any("abs-link" in error and "unsafe symlink" in error for error in errors))
            self.assertTrue(any("escape-link" in error and "unsafe symlink" in error for error in errors))
            self.assertTrue(any("cache-link" in error and "unsafe symlink" in error for error in errors))


if __name__ == "__main__":
    unittest.main()
