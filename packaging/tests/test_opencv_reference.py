import importlib.util
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

PACKAGING = Path(__file__).resolve().parents[1]
ROOT = PACKAGING.parent
sys.path.insert(0, str(PACKAGING))

from run_opencv_reference import (  # noqa: E402
    DEFAULT_FIXTURE,
    load_cv2,
    run_reference,
)


class OpenCvReferenceTest(unittest.TestCase):
    def test_missing_backend_is_typed_unavailable(self) -> None:
        with patch("run_opencv_reference.load_cv2", return_value=None):
            receipt = run_reference(DEFAULT_FIXTURE)
        self.assertEqual(receipt["status"], "unavailable")
        self.assertEqual(receipt["reason"], "opencv_or_numpy_missing")

    def test_bad_fixture_path_is_failed_without_backend_work(self) -> None:
        receipt = run_reference(ROOT / "fixtures" / "missing-opencv.json")
        self.assertEqual(receipt["status"], "failed")
        self.assertTrue(str(receipt["reason"]).startswith("manifest_read_failed:"))

    def test_pixel_limit_is_rejected_before_decode(self) -> None:
        receipt = run_reference(DEFAULT_FIXTURE, max_pixels=10)
        self.assertEqual(receipt["status"], "failed")
        self.assertIn("fixture_pixel_limit", receipt["reason"])

    @unittest.skipUnless(
        importlib.util.find_spec("cv2") is not None
        and importlib.util.find_spec("numpy") is not None,
        "optional OpenCV reference runtime is not installed",
    )
    def test_real_fixture_passes_when_backend_is_available(self) -> None:
        backend = load_cv2()
        self.assertIsNotNone(backend)
        receipt = run_reference(DEFAULT_FIXTURE, cv2_module=backend)
        self.assertEqual(receipt["status"], "passed")
        self.assertEqual(len(receipt["checks"]), 2)
        self.assertTrue(all(check["ncc"] >= 0.99 for check in receipt["checks"]))


if __name__ == "__main__":
    unittest.main()
