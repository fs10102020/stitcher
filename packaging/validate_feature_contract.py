#!/usr/bin/env python3
"""Validate the source-level contract for expanded platform capabilities."""

from __future__ import annotations

import json
import re
from pathlib import Path


CONTRACT_PATH = Path(__file__).with_name("feature_contract.json")
CAPABILITY_MATRIX_PATH = Path(__file__).with_name("capability_matrix.json")
PLATFORM_API = Path("packages/stitcher_platform_api/lib/stitcher_platform_api.dart")
ADVANCED_API = Path("packages/stitcher_platform_api/lib/advanced_services.dart")
MATRIX_PLATFORMS = {"linux", "windows", "android", "ios"}
MATRIX_STATUSES = {
    "implemented",
    "backend-optional",
    "external-receipt-required",
    "not-applicable",
}


def _validate_capability_matrix(root: Path) -> list[str]:
    matrix_path = root / CAPABILITY_MATRIX_PATH.relative_to(Path(__file__).parent.parent)
    if not matrix_path.is_file():
        return ["missing capability evidence matrix: packaging/capability_matrix.json"]
    try:
        matrix = json.loads(matrix_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        return [f"capability evidence matrix is not valid JSON: {error}"]
    if matrix.get("schemaVersion") != 1:
        return ["capability evidence matrix schemaVersion must be 1"]
    definitions = matrix.get("statusDefinitions")
    if not isinstance(definitions, dict) or set(definitions) != MATRIX_STATUSES:
        return ["capability evidence matrix status definitions are incomplete"]
    capabilities = matrix.get("capabilities")
    if not isinstance(capabilities, dict) or not capabilities:
        return ["capability evidence matrix must declare capabilities"]
    serialized = json.dumps(matrix, ensure_ascii=False).lower()
    if "deferred" in serialized:
        return ["capability evidence matrix must not use deferred status labels"]

    errors: list[str] = []
    for capability, entry in sorted(capabilities.items()):
        if not isinstance(entry, dict):
            errors.append(f"capability matrix entry {capability} must be an object")
            continue
        evidence = entry.get("evidence")
        if not isinstance(evidence, list) or not evidence:
            errors.append(f"capability matrix {capability} has no local evidence list")
        else:
            for relative in evidence:
                if not isinstance(relative, str) or not (root / relative).is_file():
                    errors.append(f"capability matrix evidence is missing: {relative}")
        platforms = entry.get("platforms")
        if not isinstance(platforms, dict) or set(platforms) != MATRIX_PLATFORMS:
            errors.append(f"capability matrix {capability} must cover all target platforms")
            continue
        for platform, result in sorted(platforms.items()):
            if not isinstance(result, dict):
                errors.append(f"capability matrix {capability}/{platform} must be an object")
                continue
            status = result.get("status")
            receipt = result.get("receipt")
            if status not in MATRIX_STATUSES:
                errors.append(f"capability matrix {capability}/{platform} has invalid status")
            if not isinstance(receipt, str) or not receipt.strip():
                errors.append(f"capability matrix {capability}/{platform} has no receipt state")
            if status == "implemented" and isinstance(receipt, str) and "missing" in receipt:
                errors.append(f"implemented capability {capability}/{platform} has a missing receipt")
    return errors


def validate(root: Path) -> list[str]:
    errors: list[str] = _validate_capability_matrix(root)
    contract_path = root / CONTRACT_PATH.relative_to(Path(__file__).parent.parent)
    if not contract_path.is_file():
        return ["missing expanded feature contract: packaging/feature_contract.json"]
    try:
        contract = json.loads(contract_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        return [f"expanded feature contract is not valid JSON: {error}"]
    if contract.get("schemaVersion") != 1:
        errors.append("expanded feature contract schemaVersion must be 1")
    capabilities = contract.get("capabilities")
    if not isinstance(capabilities, dict) or not capabilities:
        return errors + ["expanded feature contract must declare capabilities"]

    api_path = root / PLATFORM_API
    api_text = api_path.read_text(encoding="utf-8") if api_path.is_file() else ""
    advanced_path = root / ADVANCED_API
    advanced_text = (
        advanced_path.read_text(encoding="utf-8") if advanced_path.is_file() else ""
    )
    enum_match = re.search(
        r"enum\s+PlatformCapability\s*\{(?P<body>.*?)\n\}",
        api_text,
        flags=re.DOTALL,
    )
    enum_body = enum_match.group("body") if enum_match else ""
    bundle_match = re.search(
        r"class\s+PlatformServiceBundle\s*\{(?P<body>.*?)(?=\n\s*factory\s+PlatformServiceBundle\.unsupported)",
        api_text,
        flags=re.DOTALL,
    )
    bundle_body = bundle_match.group("body") if bundle_match else ""

    for capability, entry in sorted(capabilities.items()):
        if not isinstance(entry, dict):
            errors.append(f"feature contract entry {capability} must be an object")
            continue
        service_field = entry.get("serviceField")
        interface = entry.get("interface")
        implementation_files = entry.get("implementationFiles")
        if not isinstance(service_field, str) or not service_field:
            errors.append(f"feature contract {capability} has no serviceField")
        if not isinstance(interface, str) or not interface:
            errors.append(f"feature contract {capability} has no interface")
        if not isinstance(implementation_files, list) or not implementation_files:
            errors.append(f"feature contract {capability} has no implementation files")
        if capability not in enum_body:
            errors.append(f"PlatformCapability is missing {capability}")
        if service_field and not re.search(
            rf"final\s+[^;]*\b{re.escape(service_field)};", bundle_body
        ):
            errors.append(f"PlatformServiceBundle is missing {service_field}")
        if capability not in bundle_body:
            errors.append(
                f"PlatformServiceBundle does not enforce or expose {capability}"
            )
        if interface and interface not in advanced_text and capability != "canImportPhotos":
            errors.append(f"advanced service interface {interface} is missing")
        for relative in implementation_files if isinstance(implementation_files, list) else []:
            path = root / relative
            if not path.is_file():
                errors.append(f"feature {capability} implementation is missing: {relative}")
    return errors


if __name__ == "__main__":
    repository = Path(__file__).resolve().parent.parent
    failures = validate(repository)
    if failures:
        for failure in failures:
            print(f"ERROR: {failure}")
        raise SystemExit(1)
    print("expanded feature contract: PASS")
