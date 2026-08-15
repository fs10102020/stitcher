import hashlib
import json
import shutil
import struct
import subprocess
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
        return sorted(
            path
            for path in ROOT.glob("**/manifest.json")
            if path.parent.name not in {"annotations", "video", "codecs", "opencv-reference"}
        )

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

    def test_codec_fixture_contract_is_real_and_hashed(self) -> None:
        manifest_path = ROOT / "codecs" / "manifest.json"
        manifest = self.load(manifest_path)
        self.assertEqual(manifest["schemaVersion"], 1)
        self.assertEqual(manifest["source"], "../patterned-backgrounds/03.png")
        self.assertTrue((manifest_path.parent / manifest["source"]).is_file())
        for name, entry in manifest["files"].items():
            with self.subTest(codec=name):
                path = manifest_path.parent / name
                self.assertTrue(path.is_file())
                self.assertRegex(entry["mimeType"], r"^image/(webp|avif)$")
                self.assertRegex(entry["sha256"], r"^[0-9a-f]{64}$")
                self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), entry["sha256"])
        self.assertEqual(
            manifest["files"]["patterned-lossless.webp"]["decode"],
            "required",
        )
        self.assertTrue(
            manifest["files"]["patterned-lossless.avif"]["decode"].startswith(
                "backend-unavailable"
            )
        )

    def test_opencv_reference_manifest_is_bounded_and_real(self) -> None:
        manifest_path = ROOT / "opencv-reference" / "manifest.json"
        manifest = self.load(manifest_path)
        self.assertEqual(manifest["schemaVersion"], 1)
        self.assertEqual(len(manifest["pairs"]), 2)
        self.assertEqual(manifest["offsetTolerance"], 2)
        self.assertGreaterEqual(manifest["minimumNcc"], 0.99)
        for pair in manifest["pairs"]:
            for key in ("above", "below"):
                path = (manifest_path.parent / pair[key]).resolve()
                self.assertTrue(path.is_file())
                self.assertLess(path.stat().st_size, 1_000_000)

    def test_annotation_fixture_covers_all_render_contract_regions(self) -> None:
        path = ROOT / "annotations" / "manifest.json"
        manifest = self.load(path)
        self.assertEqual(manifest["schemaVersion"], 1)
        self.assertEqual(manifest["canvas"], {"width": 96, "height": 160})
        self.assertEqual(manifest["crop"], {"x": 12, "y": 20, "width": 72, "height": 120})
        self.assertEqual(manifest["scales"], [0.5, 1.0, 2.0])
        self.assertTrue((path.parent / manifest["source"]).is_file())
        self.assertTrue((path.parent / manifest["overlay"]).is_file())
        annotations = manifest["annotations"]
        self.assertEqual(len(annotations), 13)
        self.assertEqual(
            {annotation["annotationType"] for annotation in annotations},
            {
                "text",
                "line",
                "arrow",
                "rectangle",
                "ellipse",
                "freehandPath",
                "highlight",
                "blurRegion",
                "pixelateRegion",
                "solidRedaction",
                "generativeRemoval",
                "imageOverlay",
                "watermark",
            },
        )
        self.assertEqual(
            [annotation["zOrder"] for annotation in annotations],
            list(range(13)),
        )
        self.assertEqual(
            {region["name"] for region in manifest["regionChecks"]},
            {
                "solid-redaction",
                "blur",
                "pixelate",
                "generative-removal",
                "text-cjk",
                "image-overlay",
            },
        )
        self.assertEqual(
            next(annotation for annotation in annotations if annotation["id"] == "text-cjk")["text"],
            "Stitch 你好",
        )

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

        self.assertEqual(baseline["benchmarkSchemaVersion"], 2)
        timing = baseline["timing"]
        self.assertEqual(timing["metadata"]["profile"], "release")
        self.assertEqual(timing["warmupSamples"], 2)
        self.assertEqual(timing["measuredSamples"], 7)
        self.assertEqual(timing["total"]["sampleCount"], 7)
        self.assertEqual(timing["cancellation"]["sampleCount"], 5)
        self.assertEqual(
            {entry["category"] for entry in timing["categories"]},
            EXPECTED_CATEGORIES,
        )
        for entry in timing["categories"]:
            for stage in ("decode", "grouping", "alignment", "stitch", "total"):
                stats = entry[stage]
                self.assertEqual(stats["sampleCount"], 7)
                self.assertGreaterEqual(stats["medianMillis"], 0.0)
                self.assertGreaterEqual(stats["p90Millis"], stats["medianMillis"])
                self.assertGreaterEqual(stats["p95Millis"], stats["p90Millis"])
                self.assertGreaterEqual(stats["madMillis"], 0.0)

    def test_video_recording_manifest_is_complete_and_hashed(self) -> None:
        manifest_path = ROOT / "video" / "manifest.json"
        manifest = self.load(manifest_path)
        self.assertEqual(manifest["schemaVersion"], 1)
        fixtures = manifest["fixtures"]
        self.assertEqual({fixture["id"] for fixture in fixtures}, {"sdr", "pq", "hlg"})
        self.assertEqual(manifest["generator"]["frameSize"], [128, 96])
        self.assertEqual(manifest["generator"]["sourceFrameRate"], 10)
        self.assertEqual(manifest["generator"]["sourceFrameCount"], 40)

        for fixture in fixtures:
            with self.subTest(fixture=fixture["id"]):
                recording = ROOT / "video" / fixture["file"]
                probe = ROOT / "video" / fixture["probeFile"]
                self.assertTrue(recording.is_file())
                self.assertTrue(probe.is_file())
                self.assertEqual(
                    hashlib.sha256(recording.read_bytes()).hexdigest(),
                    fixture["sha256"],
                )
                self.assertEqual(
                    hashlib.sha256(probe.read_bytes()).hexdigest(),
                    fixture["probeSha256"],
                )
                timestamps = fixture["sampledTimestampsMs"]
                self.assertEqual(len(timestamps), 17)
                self.assertEqual(timestamps[0], 0)
                self.assertEqual(timestamps[-1], fixture["durationMs"] - 1)
                self.assertTrue(
                    all(above < below for above, below in zip(timestamps, timestamps[1:]))
                )
                self.assertEqual(len(fixture["sourceOffsets"]), 40)
                self.assertEqual(
                    fixture["expectedDirectionChange"],
                    {"fromOffset": 40, "toOffset": 24},
                )
                self.assertEqual(
                    fixture["expectedSelectedFrameIndices"],
                    [0, 1, 2, 3, 9, 10, 11],
                )
                self.assertEqual(
                    fixture["expectedSegments"],
                    [
                        {"direction": "forward", "frameIndices": [0, 1, 2, 3]},
                        {"direction": "reverse", "frameIndices": [3, 9, 10, 11]},
                    ],
                )
                self.assertEqual(
                    fixture["expectedBoundaryKinds"],
                    ["pause", "directionChange", "pause"],
                )
                expected_probe_pixel = fixture["toneMappedProbe"][
                    "expectedSrgbPixel"
                ]
                if fixture["id"] == "sdr":
                    self.assertEqual(fixture["probeBitDepth"], 8)
                    self.assertIsNone(fixture["probeCicp"])
                    self.assertIsNone(expected_probe_pixel)
                else:
                    self.assertEqual(fixture["probeBitDepth"], 16)
                    expected_transfer = 16 if fixture["id"] == "pq" else 18
                    self.assertEqual(fixture["probeCicp"], [9, expected_transfer, 0, 1])
                    self.assertEqual(
                        expected_probe_pixel,
                        [99, 185, 187]
                        if fixture["id"] == "pq"
                        else [99, 184, 185],
                    )

    def test_video_recordings_match_ffprobe_contract(self) -> None:
        if shutil.which("ffprobe") is None:
            self.fail("ffprobe is required for recording fixture evidence")
        manifest = self.load(ROOT / "video" / "manifest.json")
        for fixture in manifest["fixtures"]:
            with self.subTest(fixture=fixture["id"]):
                recording = ROOT / "video" / fixture["file"]
                result = subprocess.run(
                    [
                        "ffprobe",
                        "-v",
                        "error",
                        "-show_entries",
                        "format=duration:stream=codec_name,width,height,r_frame_rate,pix_fmt,color_primaries,color_transfer,color_space",
                        "-of",
                        "json",
                        str(recording),
                    ],
                    check=True,
                    capture_output=True,
                    text=True,
                )
                decoded = json.loads(result.stdout)
                stream = decoded["streams"][0]
                self.assertEqual(stream["width"], fixture["width"])
                self.assertEqual(stream["height"], fixture["height"])
                self.assertEqual(stream["r_frame_rate"], fixture["frameRate"])
                self.assertEqual(stream["codec_name"], fixture["codec"])
                self.assertEqual(stream["pix_fmt"], fixture["pixelFormat"])
                self.assertEqual(stream.get("color_primaries"), fixture["colorPrimaries"])
                self.assertEqual(stream.get("color_transfer"), fixture["colorTransfer"])
                self.assertEqual(stream.get("color_space"), fixture["colorSpace"])


if __name__ == "__main__":
    unittest.main()
