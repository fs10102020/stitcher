import json
import sys
import tempfile
import unittest
from pathlib import Path

PACKAGING = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PACKAGING))

from verify_msix_version import msix_components, validate_sequence
from verify_srcinfo import parse_srcinfo, validate as validate_srcinfo


class StoreDistributionTests(unittest.TestCase):
    def test_msix_mapping_is_deterministic_and_monotonic(self) -> None:
        self.assertEqual(msix_components("0.1.0-alpha"), (0, 1, 0, 1))
        self.assertEqual(msix_components("0.1.0-beta.12"), (0, 1, 0, 10013))
        self.assertEqual(msix_components("0.1.0-rc.4"), (0, 1, 0, 20005))
        self.assertEqual(msix_components("0.1.0"), (0, 1, 0, 65535))
        sequence = json.loads(
            (PACKAGING / "store" / "msix_upgrade_sequence.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(validate_sequence(sequence), [])

    def test_msix_rejects_unordered_or_unbounded_prereleases(self) -> None:
        with self.assertRaises(ValueError):
            msix_components("0.1.0-preview.1")
        with self.assertRaises(ValueError):
            msix_components("0.1.0-rc.10000")
        self.assertTrue(validate_sequence(["0.1.0", "0.1.0-rc.1"]))

    def test_srcinfo_contract_rejects_unpinned_recipe(self) -> None:
        values = parse_srcinfo(
            """pkgbase = stitcher-bin
pkgname = stitcher-bin
pkgver = 0.1.0
pkgrel = 1
arch = x86_64
license = MIT
url = https://github.com/fs10102020/stitcher
depends = gtk3
depends = libglvnd
depends = ffmpeg
source = stitcher-0.1.0-linux-x86_64.tar.xz::https://example.invalid/archive
source = desktop::https://raw.githubusercontent.com/fs10102020/stitcher/v0.1.0/desktop
source = metainfo::https://raw.githubusercontent.com/fs10102020/stitcher/v0.1.0/metainfo
source = icon::https://raw.githubusercontent.com/fs10102020/stitcher/v0.1.0/icon
sha256sums = 0000000000000000000000000000000000000000000000000000000000000000
sha256sums = 1111111111111111111111111111111111111111111111111111111111111111
sha256sums = 2222222222222222222222222222222222222222222222222222222222222222
sha256sums = 3333333333333333333333333333333333333333333333333333333333333333
"""
        )
        self.assertEqual(validate_srcinfo(values, "0.1.0"), [])
        values["sha256sums"][0] = "SKIP"
        self.assertTrue(validate_srcinfo(values, "0.1.0"))

    def test_store_metadata_declares_review_boundaries(self) -> None:
        metadata = json.loads(
            (PACKAGING / "store" / "STORE_METADATA.json").read_text(encoding="utf-8")
        )
        self.assertEqual(metadata["privacy"]["policyUrl"], "https://github.com/fs10102020/stitcher/blob/main/PRIVACY.md")
        self.assertEqual(metadata["release"]["reviewedLocales"], ["en-US"])
        self.assertIn("two-person", metadata["channels"]["googlePlay"]["manualReview"])
        self.assertEqual(len(metadata["listing"]["screenshots"]), 3)
        self.assertTrue((PACKAGING / "store" / "feature-graphic.png").is_file())


if __name__ == "__main__":
    unittest.main()
