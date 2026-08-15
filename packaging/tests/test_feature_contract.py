import sys
import unittest
from pathlib import Path

PACKAGING = Path(__file__).resolve().parents[1]
ROOT = PACKAGING.parent
sys.path.insert(0, str(PACKAGING))

from validate_feature_contract import validate  # noqa: E402


class FeatureContractTest(unittest.TestCase):
    def test_expanded_capabilities_have_bundle_and_adapter_contracts(self) -> None:
        self.assertEqual(validate(ROOT), [])


if __name__ == "__main__":
    unittest.main()
