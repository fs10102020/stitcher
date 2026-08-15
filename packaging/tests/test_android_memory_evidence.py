import json
import sys
import tempfile
import unittest
from pathlib import Path

PACKAGING = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PACKAGING))

from run_android_memory_evidence import (  # noqa: E402
    is_emulator,
    unavailable_receipt,
    write_json,
)


class AndroidMemoryEvidenceTests(unittest.TestCase):
    def test_classifies_qemu_as_emulator(self) -> None:
        self.assertTrue(is_emulator({"ro.kernel.qemu": "1"}))

    def test_classifies_known_physical_properties_as_physical(self) -> None:
        self.assertFalse(
            is_emulator(
                {
                    "ro.kernel.qemu": "0",
                    "ro.build.fingerprint": "google/panther/panther:14/UQ1A:user/release-keys",
                    "ro.product.model": "Pixel 7",
                    "ro.product.name": "panther",
                }
            )
        )

    def test_unavailable_receipt_is_typed_and_bounded(self) -> None:
        receipt = unavailable_receipt(
            "no_connected_device",
            adb="/tooling/adb",
            devices=[],
            detail="none",
        )
        self.assertEqual(receipt["status"], "physical_device_unavailable")
        self.assertEqual(receipt["reason"], "no_connected_device")
        self.assertEqual(receipt["schemaVersion"], 1)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "receipt.json"
            write_json(path, receipt)
            self.assertEqual(json.loads(path.read_text())["reason"], "no_connected_device")


if __name__ == "__main__":
    unittest.main()
