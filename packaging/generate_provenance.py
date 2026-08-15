#!/usr/bin/env python3
"""Create and validate an unsigned, commit-bound release checksum record.

GitHub's Sigstore attestation is produced by the hosted workflow.  This local
record is intentionally separate: it binds the exact release bytes and SBOM
to the candidate commit, but remains ``blocked`` until the repository's real
release signer is enrolled.  It never embeds a private key, token, or local
path.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any

from generate_sbom import canonical_json, load_json, validate_document as validate_sbom
from verify_release_assets import evidence_names, platform_payload_names, provenance_subject_names


VERSION_PATTERN = re.compile(
    r"^(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-[0-9A-Za-z.-]+)?$"
)
SHA_PATTERN = re.compile(r"^[0-9a-f]{40}$")
DIGEST_PATTERN = re.compile(r"^[0-9a-f]{64}$")


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def expected_sbom_name(version: str) -> str:
    return evidence_names(version)[0]


def expected_provenance_name(version: str) -> str:
    return evidence_names(version)[2]


def build_document(
    directory: Path,
    version: str,
    commit_sha: str,
    source_date_epoch: int,
    flutter_version: str,
) -> dict[str, Any]:
    if not VERSION_PATTERN.fullmatch(version):
        raise ValueError("version must be semantic version syntax")
    if not SHA_PATTERN.fullmatch(commit_sha):
        raise ValueError("commit SHA must be exactly 40 lowercase hexadecimal characters")
    if source_date_epoch < 0:
        raise ValueError("source date epoch must be non-negative")
    subjects: list[dict[str, str]] = []
    for name in provenance_subject_names(version):
        path = directory / name
        if not path.is_file() or path.is_symlink():
            raise ValueError(f"provenance subject is missing or invalid: {name}")
        subjects.append({"name": name, "sha256": sha256(path)})
    subjects.sort(key=lambda item: item["name"])
    subject_digest = hashlib.sha256(canonical_json(subjects)).hexdigest()
    sbom_name = expected_sbom_name(version)
    return {
        "schemaVersion": 1,
        "kind": "stitcher-release-provenance",
        "version": version,
        "commitSha": commit_sha,
        "sourceDateEpoch": source_date_epoch,
        "flutterVersion": flutter_version,
        "signature": {
            "status": "blocked",
            "policy": "packaging/signing-keys/RELEASE_SIGNERS",
            "reason": "release signer enrollment is pending",
        },
        "sbom": {
            "name": sbom_name,
            "sha256": next(item["sha256"] for item in subjects if item["name"] == sbom_name),
        },
        "subjects": subjects,
        "subjectsSha256": subject_digest,
    }


def validate_document(
    document: Any,
    directory: Path | None = None,
    version: str | None = None,
    expected_commit_sha: str | None = None,
    expected_source_date_epoch: int | None = None,
    expected_flutter_version: str | None = None,
) -> list[str]:
    errors: list[str] = []
    required = {
        "schemaVersion",
        "kind",
        "version",
        "commitSha",
        "sourceDateEpoch",
        "flutterVersion",
        "signature",
        "sbom",
        "subjects",
        "subjectsSha256",
    }
    if not isinstance(document, dict):
        return ["provenance must be a JSON object"]
    if set(document) != required:
        errors.append("provenance fields do not exactly match schema version 1")
    if document.get("schemaVersion") != 1 or document.get("kind") != "stitcher-release-provenance":
        errors.append("provenance kind or schema version is invalid")
    actual_version = document.get("version")
    if not isinstance(actual_version, str) or not VERSION_PATTERN.fullmatch(actual_version):
        errors.append("provenance version is invalid")
    if version is not None and actual_version != version:
        errors.append(f"provenance version is {actual_version!r}, expected {version!r}")
    commit_sha = document.get("commitSha")
    if not isinstance(commit_sha, str) or not SHA_PATTERN.fullmatch(commit_sha):
        errors.append("provenance commitSha is invalid")
    if expected_commit_sha is not None and commit_sha != expected_commit_sha:
        errors.append("provenance commitSha does not match the candidate commit")
    epoch = document.get("sourceDateEpoch")
    if not isinstance(epoch, int) or epoch < 0:
        errors.append("provenance sourceDateEpoch is invalid")
    if expected_source_date_epoch is not None and epoch != expected_source_date_epoch:
        errors.append("provenance sourceDateEpoch does not match the candidate commit")
    flutter_version = document.get("flutterVersion")
    if not isinstance(flutter_version, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", flutter_version):
        errors.append("provenance flutterVersion is invalid")
    if expected_flutter_version is not None and flutter_version != expected_flutter_version:
        errors.append("provenance flutterVersion does not match the release toolchain")
    signature = document.get("signature")
    if not isinstance(signature, dict) or set(signature) != {"status", "policy", "reason"}:
        errors.append("provenance signature block is malformed")
    elif signature.get("status") != "blocked" or signature.get("policy") != "packaging/signing-keys/RELEASE_SIGNERS":
        errors.append("local provenance must remain blocked until the enrolled signer exists")
    if not isinstance(document.get("subjects"), list) or not document["subjects"]:
        errors.append("provenance subjects must be a non-empty array")
        return sorted(set(errors))
    subjects = document["subjects"]
    names: list[str] = []
    for index, subject in enumerate(subjects):
        if not isinstance(subject, dict) or set(subject) != {"name", "sha256"}:
            errors.append(f"provenance subject[{index}] is malformed")
            continue
        name = subject.get("name")
        digest = subject.get("sha256")
        if not isinstance(name, str) or not name or "/" in name or "\\" in name or name.startswith("."):
            errors.append(f"provenance subject[{index}] has an unsafe name")
        else:
            names.append(name)
        if not isinstance(digest, str) or not DIGEST_PATTERN.fullmatch(digest):
            errors.append(f"provenance subject[{index}] has an invalid SHA-256")
    if len(names) != len(set(names)):
        errors.append("provenance subjects contain duplicates")
    if version is not None:
        expected_names = sorted(provenance_subject_names(version))
        if sorted(names) != expected_names:
            errors.append("provenance subjects do not match the exact release asset set")
    if isinstance(document.get("subjectsSha256"), str):
        expected_digest = hashlib.sha256(canonical_json(sorted(subjects, key=lambda item: item.get("name", "")))).hexdigest()
        if document["subjectsSha256"] != expected_digest:
            errors.append("provenance subjectsSha256 does not match the subject list")
    sbom = document.get("sbom")
    if not isinstance(sbom, dict) or set(sbom) != {"name", "sha256"}:
        errors.append("provenance SBOM reference is malformed")
    elif version is not None:
        if sbom.get("name") != expected_sbom_name(version):
            errors.append("provenance SBOM name is not the versioned release SBOM")
        subject = next((item for item in subjects if item.get("name") == sbom.get("name")), None)
        if subject is None or sbom.get("sha256") != subject.get("sha256"):
            errors.append("provenance SBOM digest is not bound to a subject")
    if directory is not None and version is not None:
        for subject in subjects:
            path = directory / subject["name"]
            if not path.is_file() or path.is_symlink():
                errors.append(f"provenance subject is missing from directory: {subject['name']}")
            elif sha256(path) != subject["sha256"]:
                errors.append(f"provenance subject digest mismatch: {subject['name']}")
        sbom_path = directory / expected_sbom_name(version)
        if sbom_path.is_file():
            try:
                sbom_document = load_json(sbom_path)
                errors.extend(f"SBOM: {error}" for error in validate_sbom(sbom_document))
                metadata_properties = {
                    item.get("name"): item.get("value")
                    for item in sbom_document.get("metadata", {}).get("properties", [])
                    if isinstance(item, dict)
                }
                for property_name, expected_value in (
                    ("stitcher:commit-sha", commit_sha),
                    ("stitcher:source-date-epoch", str(epoch)),
                    ("stitcher:flutter-version", flutter_version),
                ):
                    if metadata_properties.get(property_name) != expected_value:
                        errors.append(
                            f"SBOM {property_name} does not match the provenance record"
                        )
            except (OSError, ValueError, json.JSONDecodeError) as exc:
                errors.append(f"SBOM cannot be parsed: {exc}")
    return sorted(set(errors))


def write_document(path: Path, document: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.tmp")
    temporary.write_bytes(canonical_json(document))
    temporary.replace(path)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("version")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--validate", type=Path)
    parser.add_argument("--commit-sha")
    parser.add_argument("--source-date-epoch", type=int)
    parser.add_argument("--flutter-version", default="3.44.7")
    args = parser.parse_args()
    try:
        if args.validate:
            document = load_json(args.validate)
            errors = validate_document(
                document,
                args.directory,
                args.version,
                args.commit_sha,
                args.source_date_epoch,
                args.flutter_version,
            )
        else:
            if not args.output:
                parser.error("--output is required when generating provenance")
            if not args.commit_sha or args.source_date_epoch is None:
                parser.error("--commit-sha and --source-date-epoch are required when generating provenance")
            document = build_document(
                args.directory,
                args.version,
                args.commit_sha,
                args.source_date_epoch,
                args.flutter_version,
            )
            errors = validate_document(document, args.directory, args.version, args.commit_sha, args.source_date_epoch, args.flutter_version)
            if not errors:
                write_document(args.output, document)
                print(f"Wrote commit-bound provenance: {args.output}")
        if errors:
            for error in errors:
                print(f"error: {error}", file=sys.stderr)
            return 1
        if args.validate:
            print(f"Validated commit-bound provenance: {args.validate}")
    except (OSError, ValueError, RuntimeError, json.JSONDecodeError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
