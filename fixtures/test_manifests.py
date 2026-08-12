import hashlib
import json
import struct
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent
EXPECTED_CATEGORIES = {
    "floating-controls",
    "liquid-glass",
    "ordinary-scrolls/dark",
    "ordinary-scrolls/light",
    "patterned-backgrounds",
    "repeated-content",
}
EXPECTED_FLAG_NAMES = {
    "fixedHeader",
    "fixedFooter",
    "statusBarTimeChange",
    "scrollbar",
    "partialOverlap",
    "outOfOrder",
    "mixedResolution",
}
EXPORT_FORMAT_FIXTURE_SHA256 = (
    "78f6b69556433f8a7a940f508a21eaf9680b375b16fc211879c81f3c92699e5d"
)


class FixtureManifestTests(unittest.TestCase):
    @classmethod
    def manifest_paths(cls) -> list[Path]:
        return sorted(ROOT.glob("**/manifest.json"))

    @staticmethod
    def load(path: Path) -> dict:
        return json.loads(path.read_text(encoding="utf-8"))

    def test_current_fixture_inventory_is_explicit(self) -> None:
        categories = {
            self.load(path)["category"]
            for path in self.manifest_paths()
        }
        self.assertEqual(categories, EXPECTED_CATEGORIES)

    def test_manifests_reference_complete_deterministic_evidence(self) -> None:
        for path in self.manifest_paths():
            with self.subTest(category=path.parent.relative_to(ROOT).as_posix()):
                manifest = self.load(path)
                sources = manifest["sources"]
                expected_order = manifest["expectedOrder"]

                self.assertEqual(manifest["schemaVersion"], 1)
                self.assertGreaterEqual(len(sources), 2)
                self.assertEqual(
                    sorted(expected_order),
                    list(range(len(sources))),
                )
                self.assertEqual(
                    len(manifest["expectedStatuses"]),
                    len(sources) - 1,
                )
                self.assertEqual(
                    len(manifest["expectedSeamHashes"]),
                    len(sources) - 1,
                )
                self.assertGreaterEqual(manifest["offsetTolerance"], 0)
                self.assertGreaterEqual(manifest["comparisonTolerance"], 0)
                self.assertLessEqual(manifest["comparisonTolerance"], 1)
                self.assertEqual(
                    set(manifest["flags"]),
                    EXPECTED_FLAG_NAMES,
                )

                for source in sources:
                    source_path = Path(source["file"])
                    self.assertFalse(source_path.is_absolute())
                    self.assertNotIn("..", source_path.parts)
                    self.assertTrue((path.parent / source_path).is_file())

                expected_output = Path(manifest["expectedOutput"])
                self.assertFalse(expected_output.is_absolute())
                self.assertNotIn("..", expected_output.parts)
                self.assertTrue((path.parent / expected_output).is_file())
                for digest in manifest["expectedSeamHashes"]:
                    self.assertRegex(digest, r"sha256:[0-9a-f]{64}")

    def test_export_format_fixture_is_tall_deterministic_rgba(self) -> None:
        path = ROOT / "export-formats" / "tall-rgba.png"
        payload = path.read_bytes()
        self.assertEqual(payload[:8], b"\x89PNG\r\n\x1a\n")
        width, height, bit_depth, color_type = struct.unpack(
            ">IIBB", payload[16:26]
        )
        self.assertEqual((width, height), (64, 5000))
        self.assertEqual((bit_depth, color_type), (8, 6))
        self.assertEqual(hashlib.sha256(payload).hexdigest(), EXPORT_FORMAT_FIXTURE_SHA256)

    def test_committed_baseline_describes_the_same_correctness_contract(self) -> None:
        baseline = json.loads(
            (ROOT / "baseline.json").read_text(encoding="utf-8")
        )
        paths = self.manifest_paths()
        self.assertEqual(baseline["categoryCount"], len(paths))
        self.assertEqual(
            baseline["fixtureCount"],
            sum(len(self.load(path)["sources"]) for path in paths),
        )

        categories = {entry["category"]: entry for entry in baseline["categories"]}
        self.assertEqual(set(categories), EXPECTED_CATEGORIES)
        for path in paths:
            manifest = self.load(path)
            entry = categories[manifest["category"]]
            expected_order = manifest["expectedOrder"]
            expected_offsets = [
                manifest["sources"][index]["offsetY"] or 0
                for index in expected_order[1:]
            ]
            self.assertEqual(entry["sourceCount"], len(manifest["sources"]))
            self.assertEqual(entry["groupOrder"], [expected_order])
            self.assertEqual(entry["expectedGroupCount"], manifest["expectedGroupCount"])
            self.assertEqual(entry["statuses"], manifest["expectedStatuses"])
            self.assertEqual(entry["offsetsY"], expected_offsets)
            self.assertEqual(entry["seamHashes"], manifest["expectedSeamHashes"])


if __name__ == "__main__":
    unittest.main()
