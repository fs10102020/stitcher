import json
import sys
import tempfile
import unittest
from pathlib import Path

PACKAGING = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PACKAGING))

from generate_provenance import build_document, validate_document as validate_provenance  # noqa: E402
from generate_sbom import generate_document, validate_document as validate_sbom  # noqa: E402
from verify_release_assets import evidence_names, platform_payload_names  # noqa: E402
from verify_release_version import workspace_version  # noqa: E402


def minimal_component(*, license_expression: str = "MIT", properties=None) -> dict:
    return {
        "bom-ref": "pkg:generic/example@1.0.0",
        "type": "library",
        "name": "example",
        "version": "1.0.0",
        "purl": "pkg:generic/example@1.0.0",
        "licenses": [{"expression": license_expression}],
        "properties": properties
        or [
            {"name": "stitcher:directness", "value": "direct"},
            {"name": "stitcher:license-evidence", "value": "fixture"},
            {"name": "stitcher:license-review", "value": "not-required"},
            {"name": "stitcher:lock-status", "value": "workspace-path"},
            {"name": "stitcher:source", "value": "fixture"},
        ],
    }


def minimal_sbom() -> dict:
    component = minimal_component()
    return {
        "bomFormat": "CycloneDX",
        "specVersion": "1.5",
        "serialNumber": "urn:uuid:00000000-0000-0000-0000-000000000000",
        "version": 1,
        "metadata": {
            "component": component,
            "properties": [
                {"name": "stitcher:commit-sha", "value": "a" * 40},
                {"name": "stitcher:flutter-version", "value": "3.44.7"},
                {"name": "stitcher:source-date-epoch", "value": "0"},
            ],
        },
        "components": [component],
    }


class SbomProvenanceTests(unittest.TestCase):
    def test_license_records_are_required_and_policy_checked(self) -> None:
        self.assertEqual(validate_sbom(minimal_sbom()), [])

        missing = minimal_sbom()
        missing["components"][0]["licenses"] = []
        self.assertTrue(any("exactly one license" in error for error in validate_sbom(missing)))

        unapproved = minimal_sbom()
        unapproved["components"][0]["licenses"] = [{"expression": "GPL-3.0-only"}]
        self.assertTrue(any("unapproved license" in error for error in validate_sbom(unapproved)))

        noassertion = minimal_sbom()
        noassertion["components"][0]["licenses"] = [{"expression": "NOASSERTION"}]
        noassertion["components"][0]["properties"] = [
            item
            for item in noassertion["components"][0]["properties"]
            if item["name"] != "stitcher:license-evidence"
        ]
        self.assertTrue(any("NOASSERTION" in error for error in validate_sbom(noassertion)))

    def test_duplicate_and_malformed_component_records_are_rejected(self) -> None:
        duplicate = minimal_sbom()
        duplicate["components"].append(minimal_component())
        errors = validate_sbom(duplicate)
        self.assertTrue(any("duplicate bom-ref" in error for error in errors))
        self.assertTrue(any("duplicate purl" in error for error in errors))

        malformed = minimal_sbom()
        malformed["components"][0]["properties"].append({"name": "broken"})
        self.assertTrue(any("malformed property" in error for error in validate_sbom(malformed)))

    def test_repository_sbom_is_deterministic_and_path_free(self) -> None:
        root = PACKAGING.parent
        expected_version = workspace_version((root / "Cargo.toml").read_text(encoding="utf-8"))
        first = generate_document(root, "a" * 40, 0, "3.44.7")
        second = generate_document(root, "a" * 40, 0, "3.44.7")
        self.assertEqual(first, second)
        self.assertEqual(first["metadata"]["component"]["version"], expected_version)
        self.assertEqual(validate_sbom(first), [])
        serialized = json.dumps(first, sort_keys=True)
        self.assertNotIn(str(root), serialized)
        self.assertNotIn("/home/", serialized)
        self.assertGreater(len(first["components"]), 300)

    def test_provenance_binds_exact_subjects_and_rejects_tampering(self) -> None:
        version = "1.2.3"
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            for name in platform_payload_names(version):
                (directory / name).write_bytes(name.encode("utf-8"))
            sbom_path = directory / evidence_names(version)[0]
            sbom_path.write_text(json.dumps(minimal_sbom(), sort_keys=True) + "\n", encoding="utf-8")
            document = build_document(directory, version, "a" * 40, 0, "3.44.7")
            self.assertEqual(
                document,
                build_document(directory, version, "a" * 40, 0, "3.44.7"),
            )
            self.assertEqual(
                validate_provenance(document, directory, version, "a" * 40, 0, "3.44.7"),
                [],
            )
            (directory / platform_payload_names(version)[0]).write_bytes(b"tampered")
            self.assertTrue(
                any("digest mismatch" in error for error in validate_provenance(document, directory, version))
            )

    def test_provenance_rejects_sbom_metadata_drift(self) -> None:
        version = "1.2.3"
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            for name in platform_payload_names(version):
                (directory / name).write_bytes(name.encode("utf-8"))
            sbom = minimal_sbom()
            sbom["metadata"]["properties"][0]["value"] = "b" * 40
            sbom_path = directory / evidence_names(version)[0]
            sbom_path.write_text(json.dumps(sbom, sort_keys=True) + "\n", encoding="utf-8")
            document = build_document(directory, version, "a" * 40, 0, "3.44.7")
            errors = validate_provenance(
                document,
                directory,
                version,
                "a" * 40,
                0,
                "3.44.7",
            )
            self.assertTrue(any("does not match the provenance record" in error for error in errors))


if __name__ == "__main__":
    unittest.main()
