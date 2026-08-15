import json
import tempfile
import unittest
from pathlib import Path

import sys

PACKAGING = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PACKAGING))

from validate_coverage import parse_lcov, validate_contract


class CoverageContractTests(unittest.TestCase):
    def test_parser_counts_lines_and_branches(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            report = Path(temporary) / "sample.lcov"
            report.write_text(
                """SF:sample.dart
DA:1,1
DA:2,0
BRDA:1,0,0,1
BRDA:2,0,0,0
end_of_record
""",
                encoding="utf-8",
            )
            record = parse_lcov(report)["sample.dart"]
            self.assertEqual((record.lines_found, record.lines_hit), (2, 1))
            self.assertEqual((record.branches_found, record.branches_hit), (2, 1))

    def test_contract_excludes_generated_records_and_enforces_target(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            report = root / "report.lcov"
            report.write_text(
                """SF:apps/stitcher/lib/target.dart
DA:1,1
DA:2,1
DA:3,1
BRDA:1,0,0,1
BRDA:2,0,0,1
end_of_record
SF:apps/stitcher/lib/bridge/generated/frb_generated.dart
DA:1,0
end_of_record
""",
                encoding="utf-8",
            )
            contract = root / "contract.json"
            contract.write_text(
                json.dumps(
                    {
                        "schemaVersion": 1,
                        "generatedExcludes": ["**/generated/**"],
                        "reports": [
                            {
                                "name": "sample",
                                "path": "report.lcov",
                                "targets": [
                                    {
                                        "source": "apps/stitcher/lib/target.dart",
                                        "line": 100,
                                        "branch": 100,
                                    }
                                ],
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            errors = validate_contract(contract, root)
            self.assertEqual(errors, [])

            bad_contract = json.loads(contract.read_text(encoding="utf-8"))
            bad_contract["reports"][0]["targets"][0]["line"] = 101
            contract.write_text(json.dumps(bad_contract), encoding="utf-8")
            errors = validate_contract(contract, root)
            self.assertEqual(len(errors), 1)
            self.assertIn("line coverage", errors[0])


if __name__ == "__main__":
    unittest.main()
