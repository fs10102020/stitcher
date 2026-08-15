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
                archive.writestr("stitcher.exe", b"MZ allowed")
                archive.writestr("rogue.exe", b"MZ undeclared")
                archive.writestr("signing.pem", b"-----BEGIN PRIVATE KEY-----")
            errors: list[str] = []
            validate_zip_content(
                archive_path,
                errors,
                "test package",
                allowed_executables=("stitcher.exe",),
                shared_library_prefixes=("",),
            )
            self.assertTrue(any("undeclared executable" in error for error in errors))
            self.assertTrue(any("signing/key material" in error for error in errors))

    def test_extracted_tree_rejects_symlink_and_cache(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "AppRun").write_text("#!/bin/sh\n", encoding="utf-8")
            (root / "AppRun").chmod(0o755)
            (root / "cache").mkdir()
            (root / "cache" / "ignored.so").write_bytes(b"so")
            (root / "link").symlink_to(root / "AppRun")
            errors: list[str] = []
            validate_tree_content(
                root,
                errors,
                "tree",
                allowed_executables=("AppRun",),
                shared_library_prefixes=("usr/lib",),
            )
            self.assertTrue(any("build/cache material" in error for error in errors))
            self.assertTrue(any("symlink" in error for error in errors))


if __name__ == "__main__":
    unittest.main()
