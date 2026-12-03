import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

PACKAGING = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PACKAGING))

from verify_android_package import (  # noqa: E402
    EXPECTED_PERMISSIONS,
    normalize_digest,
    parse_badging,
    parse_permissions,
    parse_single_digest,
    verify,
)


class AndroidPackageContractTests(unittest.TestCase):
    def test_parsers_normalize_identity_digest_and_permissions(self) -> None:
        self.assertEqual(
            parse_badging(
                "package: name='com.stitcher.stitcher' "
                "versionCode='7' versionName='1.2.3'\n"
            ),
            ("com.stitcher.stitcher", "7", "1.2.3"),
        )
        self.assertEqual(
            parse_permissions(
                "uses-permission: name='android.permission.READ_MEDIA_IMAGES'\n"
                "uses-permission: name='android.permission.READ_MEDIA_IMAGES'\n"
            ),
            frozenset({"android.permission.READ_MEDIA_IMAGES"}),
        )
        self.assertEqual(normalize_digest("aa:" * 31 + "aa"), "AA" * 32)
        self.assertEqual(
            parse_single_digest(
                "Signer #1 certificate SHA-256 digest: " + ":".join(["aa"] * 32)
            ),
            "AA" * 32,
        )

    def test_parsers_reject_ambiguous_or_malformed_metadata(self) -> None:
        with self.assertRaises(ValueError):
            parse_badging(
                "package: name='one' versionCode='1' versionName='1.0.0'\n"
                "package: name='two' versionCode='2' versionName='2.0.0'\n"
            )
        with self.assertRaises(ValueError):
            parse_single_digest("SHA256: 00\nSHA256: 11\n")
        with self.assertRaises(ValueError):
            normalize_digest("not-a-digest")

    def test_verify_rejects_extra_permission_and_missing_abi(self) -> None:
        digest = "AB" * 32
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            apk = root / "app.apk"
            aab = root / "app.aab"
            with zipfile.ZipFile(apk, "w") as archive:
                archive.writestr("lib/arm64-v8a/libapp.so", b"so")
                archive.writestr("lib/x86_64/libapp.so", b"so")
                archive.writestr("AndroidManifest.xml", b"manifest")
            with zipfile.ZipFile(aab, "w") as archive:
                archive.writestr("base/lib/arm64-v8a/libapp.so", b"so")
                archive.writestr("base/manifest/AndroidManifest.xml", b"manifest")

            def fake_tool(command: list[str], description: str) -> str:
                if description == "apksigner":
                    return f"Signer #1 certificate SHA-256 digest: {digest}\n"
                if description == "keytool":
                    return f"SHA256: {digest}\n"
                if description == "aapt2 badging":
                    return "package: name='com.stitcher.stitcher' versionCode='7' versionName='1.2.3'\n"
                if description == "aapt2 permissions":
                    permissions = sorted(EXPECTED_PERMISSIONS | {"android.permission.INTERNET"})
                    return "".join(f"uses-permission: name='{item}'\n" for item in permissions)
                return ""

            with patch("verify_android_package.run_tool", side_effect=fake_tool):
                errors = verify(
                    apk=apk,
                    aab=aab,
                    apksigner=root / "apksigner",
                    aapt2=root / "aapt2",
                    expected_digest=digest,
                    expected_version="1.2.3",
                    expected_version_code="7",
                )
            self.assertTrue(any("permissions differ" in error for error in errors))
            self.assertTrue(any("missing required native ABIs" in error for error in errors))

    def test_expected_permissions_include_media_projection_foreground_service(self) -> None:
        self.assertEqual(
            EXPECTED_PERMISSIONS,
            frozenset(
                {
                    "android.permission.FOREGROUND_SERVICE",
                    "android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION",
                    "android.permission.READ_EXTERNAL_STORAGE",
                    "android.permission.READ_MEDIA_IMAGES",
                    "android.permission.READ_MEDIA_VISUAL_USER_SELECTED",
                    "android.permission.WRITE_EXTERNAL_STORAGE",
                }
            ),
        )

    def test_verify_accepts_exact_allowlist_and_rejects_missing_foreground_permission(self) -> None:
        digest = "AB" * 32
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            apk = root / "app.apk"
            aab = root / "app.aab"
            with zipfile.ZipFile(apk, "w") as archive:
                archive.writestr("lib/armeabi-v7a/libapp.so", b"so")
                archive.writestr("lib/arm64-v8a/libapp.so", b"so")
                archive.writestr("lib/x86_64/libapp.so", b"so")
                archive.writestr("AndroidManifest.xml", b"manifest")
            with zipfile.ZipFile(aab, "w") as archive:
                archive.writestr("base/lib/armeabi-v7a/libapp.so", b"so")
                archive.writestr("base/lib/arm64-v8a/libapp.so", b"so")
                archive.writestr("base/lib/x86_64/libapp.so", b"so")
                archive.writestr("base/manifest/AndroidManifest.xml", b"manifest")

            granted = list(sorted(EXPECTED_PERMISSIONS))

            def fake_tool(command: list[str], description: str) -> str:
                if description == "apksigner":
                    return f"Signer #1 certificate SHA-256 digest: {digest}\n"
                if description == "keytool":
                    return f"SHA256: {digest}\n"
                if description == "aapt2 badging":
                    return "package: name='com.stitcher.stitcher' versionCode='7' versionName='1.2.3'\n"
                if description == "aapt2 permissions":
                    return "".join(f"uses-permission: name='{item}'\n" for item in granted)
                return ""

            with patch("verify_android_package.run_tool", side_effect=fake_tool):
                self.assertEqual(
                    verify(
                        apk=apk,
                        aab=aab,
                        apksigner=root / "apksigner",
                        aapt2=root / "aapt2",
                        expected_digest=digest,
                        expected_version="1.2.3",
                        expected_version_code="7",
                    ),
                    [],
                )

                granted = sorted(
                    EXPECTED_PERMISSIONS
                    - {"android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION"}
                )
                errors = verify(
                    apk=apk,
                    aab=aab,
                    apksigner=root / "apksigner",
                    aapt2=root / "aapt2",
                    expected_digest=digest,
                    expected_version="1.2.3",
                    expected_version_code="7",
                )
            self.assertTrue(any("permissions differ" in error for error in errors))


if __name__ == "__main__":
    unittest.main()
