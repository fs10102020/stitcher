import json
import tempfile
import unittest
from pathlib import Path

import sys

PACKAGING = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PACKAGING))

from validate_coverage import DEFAULT_CONTRACT, _is_generated, parse_lcov, validate_contract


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

    def test_live_coverage_contract_targets_exist_and_are_non_generated(self) -> None:
        root = PACKAGING.parent
        contract = json.loads(DEFAULT_CONTRACT.read_text(encoding="utf-8"))
        self.assertEqual(contract.get("schemaVersion"), 1)
        excludes = [str(pattern) for pattern in contract.get("generatedExcludes", [])]
        self.assertTrue(excludes)
        reports = contract.get("reports", [])
        self.assertTrue(reports)
        seen_names: set[str] = set()
        for report in reports:
            name = report["name"]
            self.assertNotIn(name, seen_names)
            seen_names.add(name)
            self.assertTrue(report["path"])
            targets = report["targets"]
            self.assertTrue(targets, f"{name} must declare at least one target")
            for target in targets:
                source = str(target["source"])
                self.assertTrue((root / source).is_file(), f"coverage target does not exist: {source}")
                self.assertFalse(
                    _is_generated(source, excludes),
                    f"coverage target matches generatedExcludes: {source}",
                )
                self.assertGreater(float(target["line"]), 0.0)
                self.assertLessEqual(float(target["line"]), 100.0)
                if "branch" in target:
                    self.assertGreater(float(target["branch"]), 0.0)
                    self.assertLessEqual(float(target["branch"]), 100.0)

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
SF:apps/stitcher/lib/no_branch.dart
DA:1,1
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

            # Line threshold failure
            bad_contract = json.loads(contract.read_text(encoding="utf-8"))
            bad_contract["reports"][0]["targets"][0]["line"] = 101
            contract.write_text(json.dumps(bad_contract), encoding="utf-8")
            errors = validate_contract(contract, root)
            self.assertEqual(len(errors), 1)
            self.assertIn("line coverage", errors[0])

            # Branch threshold failure
            bad_contract["reports"][0]["targets"][0]["line"] = 100
            bad_contract["reports"][0]["targets"][0]["branch"] = 101
            contract.write_text(json.dumps(bad_contract), encoding="utf-8")
            errors = validate_contract(contract, root)
            self.assertEqual(len(errors), 1)
            self.assertIn("branch coverage", errors[0])

            # Missing branch records when branch threshold declared
            bad_contract["reports"][0]["targets"] = [
                {"source": "apps/stitcher/lib/no_branch.dart", "line": 100, "branch": 50}
            ]
            contract.write_text(json.dumps(bad_contract), encoding="utf-8")
            errors = validate_contract(contract, root)
            self.assertEqual(len(errors), 1)
            self.assertIn("no branch records", errors[0])

            # Missing target in LCOV + generated target rejection
            bad_contract["reports"][0]["targets"] = [
                {"source": "apps/stitcher/lib/missing.dart", "line": 50},
                {"source": "apps/stitcher/lib/bridge/generated/frb_generated.dart", "line": 50},
            ]
            contract.write_text(json.dumps(bad_contract), encoding="utf-8")
            errors = validate_contract(contract, root)
            self.assertTrue(any("target missing from LCOV" in item for item in errors))
            self.assertTrue(any("target is generated" in item for item in errors))

            # Missing LCOV report file
            bad_contract["reports"][0]["path"] = "does_not_exist.lcov"
            contract.write_text(json.dumps(bad_contract), encoding="utf-8")
            errors = validate_contract(contract, root)
            self.assertTrue(any("missing LCOV report" in item for item in errors))

            # Invalid schemaVersion
            bad_contract["schemaVersion"] = 2
            contract.write_text(json.dumps(bad_contract), encoding="utf-8")
            errors = validate_contract(contract, root)
            self.assertEqual(errors, ["coverage contract schemaVersion must be 1"])


if __name__ == "__main__":
    unittest.main()
