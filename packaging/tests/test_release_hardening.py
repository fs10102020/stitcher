import sys
import unittest
from pathlib import Path

PACKAGING = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PACKAGING))

from verify_release_assets import verify_build_metadata
from verify_release_version import consistency_mismatches


class ReleaseHardeningTests(unittest.TestCase):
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

    def test_build_metadata_rejects_internal_version_drift(self) -> None:
        errors: list[str] = []
        verify_build_metadata(
            b"Product: Cross-Platform Stitch\nVersion: 1.2.4\nPlatform: linux-x86_64\n",
            "1.2.3",
            "linux-x86_64",
            errors,
            "fixture",
        )
        self.assertEqual(len(errors), 1)
        self.assertIn("Version='1.2.4'", errors[0])


if __name__ == "__main__":
    unittest.main()
