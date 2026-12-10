#!/usr/bin/env python3
"""Generate and validate a deterministic, repository-scoped CycloneDX SBOM.

The generator deliberately inventories lockfiles and checked-in declarations,
not a developer's whole package cache.  It never emits absolute paths, tokens,
media names, or package contents.  ``NOASSERTION`` is an explicit license
record, not a guessed license; it must carry evidence and a review marker.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import tomllib
import urllib.parse
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable

from verify_release_version import workspace_version


ROOT = Path(__file__).resolve().parent.parent
POLICY_PATH = ROOT / "packaging" / "dependency_policy.json"
SCHEMA_PATH = ROOT / "packaging" / "sbom_schema.json"
VERSION_PATTERN = re.compile(r"^(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-[0-9A-Za-z.-]+)?$")
SHA_PATTERN = re.compile(r"^[0-9a-f]{40}$")


def canonical_json(value: Any) -> bytes:
    return (json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n").encode("utf-8")


def load_json(path: Path) -> dict[str, Any]:
    with path.open("r", encoding="utf-8") as source:
        value = json.load(source)
    if not isinstance(value, dict):
        raise ValueError(f"{path} must contain a JSON object")
    return value


def git_value(root: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", *args], cwd=root, text=True, capture_output=True, check=False
    )
    if result.returncode != 0 or not result.stdout.strip():
        raise RuntimeError(f"could not resolve git {' '.join(args)}")
    return result.stdout.strip()


def normalize_license(value: str | None) -> str:
    if not value:
        return "NOASSERTION"
    expression = value.strip()
    expression = re.sub(r"\s*/\s*", " OR ", expression)
    expression = re.sub(r"\s+", " ", expression)
    return expression


def license_choice(expression: str) -> list[dict[str, dict[str, str]]]:
    if expression == "NOASSERTION":
        return [{"expression": expression}]
    return [{"expression": expression}]


def component_properties(values: dict[str, str | Iterable[str]]) -> list[dict[str, str]]:
    result: list[dict[str, str]] = []
    for name, raw in sorted(values.items()):
        if isinstance(raw, str):
            result.append({"name": name, "value": raw})
        else:
            result.append({"name": name, "value": ",".join(sorted(set(raw)))})
    return result


def purl(ecosystem: str, name: str, version: str) -> str:
    encoded_name = urllib.parse.quote(name, safe="/@._-+")
    encoded_version = urllib.parse.quote(version, safe="._+-")
    return f"pkg:{ecosystem}/{encoded_name}@{encoded_version}"


def new_component(
    *,
    ecosystem: str,
    name: str,
    version: str,
    component_type: str,
    license_expression: str,
    source: str,
    lock_status: str,
    license_evidence: str,
    direct: str = "transitive",
    checksum: str | None = None,
    license_file: str | None = None,
    dependencies: Iterable[str] = (),
) -> dict[str, Any]:
    ref = purl(ecosystem, name, version)
    properties: dict[str, str | Iterable[str]] = {
        "stitcher:directness": direct,
        "stitcher:license-evidence": license_evidence,
        "stitcher:license-review": "required" if license_expression == "NOASSERTION" else "not-required",
        "stitcher:lock-status": lock_status,
        "stitcher:source": source,
    }
    if checksum:
        properties["stitcher:checksum"] = checksum
    if license_file:
        # Only a safe basename is retained.  The source archive remains the
        # authority; an absolute developer cache path must never enter an SBOM.
        properties["stitcher:license-file"] = Path(license_file).name
    return {
        "bom-ref": ref,
        "type": component_type,
        "name": name,
        "version": version,
        "purl": ref,
        "licenses": license_choice(license_expression),
        "properties": component_properties(properties),
        **({"dependsOn": sorted(set(dependencies))} if dependencies else {}),
    }


def properties_map(component: dict[str, Any]) -> dict[str, str]:
    return {
        item["name"]: item["value"]
        for item in component.get("properties", [])
        if isinstance(item, dict) and isinstance(item.get("name"), str) and isinstance(item.get("value"), str)
    }


def merge_component(components: dict[str, dict[str, Any]], value: dict[str, Any]) -> None:
    ref = value["bom-ref"]
    existing = components.get(ref)
    if existing is None:
        components[ref] = value
        return
    old_properties = properties_map(existing)
    new_properties = properties_map(value)
    for key in ("stitcher:checksum", "stitcher:source", "stitcher:lock-status"):
        if old_properties.get(key) and new_properties.get(key) and old_properties[key] != new_properties[key]:
            raise ValueError(f"conflicting {key} for {ref}")
    for key, value_text in new_properties.items():
        if key == "stitcher:lock-files":
            continue
        old_properties[key] = value_text
    lock_files = set(filter(None, old_properties.get("stitcher:lock-files", "").split(",")))
    lock_files.update(filter(None, new_properties.get("stitcher:lock-files", "").split(",")))
    if lock_files:
        old_properties["stitcher:lock-files"] = ",".join(sorted(lock_files))
    existing["properties"] = component_properties(old_properties)
    existing["dependsOn"] = sorted(set(existing.get("dependsOn", [])) | set(value.get("dependsOn", [])))


def cargo_lock_checksums(root: Path) -> dict[tuple[str, str, str], str]:
    with (root / "Cargo.lock").open("rb") as source:
        lock = tomllib.load(source)
    result: dict[tuple[str, str, str], str] = {}
    for package in lock.get("package", []):
        if not isinstance(package, dict):
            continue
        source_name = str(package.get("source", "workspace"))
        checksum = package.get("checksum")
        if checksum:
            result[(str(package["name"]), str(package["version"]), source_name)] = str(checksum)
    return result


def cargo_components(root: Path) -> list[dict[str, Any]]:
    environment = os.environ.copy()
    environment.update({"CARGO_NET_OFFLINE": "true", "CARGO_TERM_COLOR": "never"})
    result = subprocess.run(
        ["cargo", "metadata", "--locked", "--offline", "--format-version", "1"],
        cwd=root,
        env=environment,
        text=True,
        capture_output=True,
        check=False,
    )
    if result.returncode != 0:
        raise RuntimeError("offline cargo metadata failed: " + result.stderr[-1200:].strip())
    metadata = json.loads(result.stdout)
    checksums = cargo_lock_checksums(root)
    by_identity = {
        (
            str(package["name"]),
            str(package["version"]),
            str(package.get("source") or "workspace"),
        ): package
        for package in metadata.get("packages", [])
    }
    components: list[dict[str, Any]] = []
    for identity in sorted(by_identity):
        name, version, source_id = identity
        package = by_identity[identity]
        is_workspace = source_id == "workspace"
        source = "workspace" if is_workspace else "cargo-registry"
        lock_status = "workspace-path" if is_workspace else "cargo-lock"
        checksum = checksums.get((name, version, source_id))
        if not is_workspace and not checksum:
            raise ValueError(f"Cargo.lock has no checksum for {name}@{version}")
        license_expression = normalize_license(package.get("license"))
        dependencies = [
            purl(
                "cargo",
                str(dependency["name"]),
                str(next_package["version"]),
            )
            for dependency in package.get("dependencies", [])
            for next_package in metadata.get("packages", [])
            if next_package.get("name") == dependency.get("name")
            and (next_package.get("source") or "workspace")
            == (dependency.get("source") or "workspace")
        ]
        component = new_component(
            ecosystem="cargo",
            name=name,
            version=version,
            component_type="library",
            license_expression=license_expression,
            source=source,
            lock_status=lock_status,
            license_evidence="cargo-metadata" if package.get("license") else "cargo-license-file-declared",
            direct="workspace" if is_workspace else "transitive",
            checksum=checksum,
            license_file=package.get("license_file"),
            dependencies=dependencies,
        )
        components.append(component)
    return components


def pub_lock_components(root: Path) -> list[dict[str, Any]]:
    try:
        import yaml  # type: ignore
    except ImportError as exc:
        raise RuntimeError("PyYAML is required to read committed pub locks") from exc
    components_by_ref: dict[str, dict[str, Any]] = {}
    lock_paths = [
        root / "apps" / "stitcher" / "pubspec.lock",
        root / "apps" / "stitcher" / "rust_builder" / "cargokit" / "build_tool" / "pubspec.lock",
        root / "apps" / "stitcher" / "rust_builder" / "cargokit" / "build_tool" / "runner_pubspec.lock",
    ]
    for lock_path in lock_paths:
        with lock_path.open("r", encoding="utf-8") as source:
            lock = yaml.safe_load(source) or {}
        packages = lock.get("packages", {})
        if not isinstance(packages, dict):
            raise ValueError(f"{lock_path} packages section is malformed")
        lock_label = lock_path.relative_to(root).as_posix()
        for name in sorted(packages):
            package = packages[name]
            if not isinstance(package, dict) or not isinstance(package.get("version"), str):
                raise ValueError(f"{lock_label} has malformed package {name}")
            description = package.get("description") or {}
            source_name = str(package.get("source", "unknown"))
            if source_name == "hosted":
                ecosystem = "dart"
                source = "pub-hosted"
                lock_status = "pub-lock"
                checksum = description.get("sha256") if isinstance(description, dict) else None
                if not checksum or not re.fullmatch(r"[0-9a-f]{64}", str(checksum)):
                    raise ValueError(f"{lock_label} has no valid hosted checksum for {name}")
            elif source_name == "sdk":
                ecosystem = "dart"
                source = "flutter-sdk"
                lock_status = "sdk"
                checksum = None
            elif source_name == "path":
                ecosystem = "dart"
                source = "workspace-path"
                lock_status = "workspace-path"
                checksum = None
            else:
                ecosystem = "dart"
                source = "pub-unknown"
                lock_status = "pub-lock"
                checksum = None
            direct = str(package.get("dependency", "transitive"))
            component = new_component(
                ecosystem=ecosystem,
                name=str(name),
                version=str(package["version"]),
                component_type="library",
                license_expression="NOASSERTION",
                source=source,
                lock_status=lock_status,
                license_evidence="pub lock does not carry SPDX license metadata",
                direct=direct,
                checksum=str(checksum) if checksum else None,
            )
            component["properties"].append({"name": "stitcher:lock-files", "value": lock_label})
            component["properties"] = sorted(component["properties"], key=lambda item: item["name"])
            merge_component(components_by_ref, component)
    return list(components_by_ref.values())


def gradle_components(root: Path) -> list[dict[str, Any]]:
    files = [
        root / "apps" / "stitcher" / "android" / "settings.gradle.kts",
        root / "apps" / "stitcher" / "android" / "app" / "build.gradle.kts",
        root / "apps" / "stitcher" / "rust_builder" / "android" / "build.gradle",
    ]
    components: dict[str, dict[str, Any]] = {}
    lock_path = root / "apps" / "stitcher" / "android" / "app" / "gradle.lockfile"
    if not lock_path.is_file():
        raise ValueError(f"required Gradle lockfile is missing: {lock_path.relative_to(root)}")
    locked: dict[str, tuple[str, str]] = {}
    for line in lock_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or line == "empty=":
            continue
        coordinate, separator, configurations = line.partition("=")
        if not separator or configurations == "" or coordinate.count(":") != 2:
            raise ValueError(f"malformed Gradle lock entry: {line}")
        group, artifact, version = coordinate.split(":", 2)
        if not group or not artifact or not version:
            raise ValueError(f"malformed Gradle module coordinate: {line}")
        if coordinate in locked:
            raise ValueError(f"duplicate Gradle lock entry: {coordinate}")
        locked[coordinate] = (version, configurations)
        component = new_component(
            ecosystem="maven",
            name=f"{group}:{artifact}",
            version=version,
            component_type="library",
            license_expression="NOASSERTION",
            source="gradle-lock",
            lock_status="gradle-lock",
            license_evidence="Gradle lock has no license metadata",
            direct="transitive",
        )
        component["properties"].extend(
            [
                {"name": "stitcher:configuration", "value": configurations},
                {"name": "stitcher:lock-files", "value": lock_path.relative_to(root).as_posix()},
            ]
        )
        component["properties"] = sorted(component["properties"], key=lambda item: item["name"])
        merge_component(components, component)
    plugin_pattern = re.compile(r'id\(["\']([^"\']+)["\']\)\s+version\s+["\']([^"\']+)["\']')
    dependency_pattern = re.compile(r'(?:implementation|api|classpath|testImplementation)\s*\(["\']([^:"\']+):([^:"\']+):([^"\']+)["\']\)')
    for path in files:
        text = path.read_text(encoding="utf-8")
        for group, version in plugin_pattern.findall(text):
            component = new_component(
                ecosystem="maven",
                name=group,
                version=version,
                component_type="framework",
                license_expression="NOASSERTION",
                source="gradle-plugin-declaration",
                lock_status="gradle-declaration",
                license_evidence="Gradle declaration has no license metadata",
                direct="direct",
            )
            component["properties"].append({"name": "stitcher:coordinate-kind", "value": "plugin-id"})
            component["properties"] = sorted(component["properties"], key=lambda item: item["name"])
            merge_component(components, component)
        for group, artifact, version in dependency_pattern.findall(text):
            coordinate = f"{group}:{artifact}:{version}"
            matching_versions = [
                (locked_coordinate.split(":", 2)[2], lock_metadata)
                for locked_coordinate, lock_metadata in locked.items()
                if locked_coordinate.startswith(f"{group}:{artifact}:")
            ]
            resolved_version = matching_versions[0][0] if matching_versions else version
            is_locked = bool(matching_versions)
            component = new_component(
                ecosystem="maven",
                name=f"{group}:{artifact}",
                version=resolved_version,
                component_type="library",
                license_expression="NOASSERTION",
                source="gradle-lock" if is_locked else "gradle-maven-declaration",
                lock_status="gradle-lock" if is_locked else "gradle-declaration",
                license_evidence=(
                    "Gradle lock and declaration have no license metadata"
                    if is_locked
                    else "Gradle declaration has no license metadata"
                ),
                direct="direct",
            )
            component["properties"].extend(
                [{"name": "stitcher:coordinate-kind", "value": "maven"}]
            )
            if resolved_version != version:
                component["properties"].append(
                    {"name": "stitcher:declared-version", "value": version}
                )
            if is_locked:
                component["properties"].append(
                    {"name": "stitcher:lock-files", "value": lock_path.relative_to(root).as_posix()}
                )
            component["properties"] = sorted(component["properties"], key=lambda item: item["name"])
            merge_component(components, component)
    wrapper = root / "apps" / "stitcher" / "android" / "gradle" / "wrapper" / "gradle-wrapper.properties"
    wrapper_text = wrapper.read_text(encoding="utf-8")
    match = re.search(r"gradle-([0-9.]+)-(?:all|bin)\.zip", wrapper_text)
    if match:
        component = new_component(
            ecosystem="generic",
            name="gradle",
            version=match.group(1),
            component_type="framework",
            license_expression="NOASSERTION",
            source="gradle-wrapper-declaration",
            lock_status="toolchain-declaration",
            license_evidence="Gradle wrapper declaration has no license metadata",
            direct="build-tool",
        )
        component["properties"].append({"name": "stitcher:network-source", "value": "services.gradle.org"})
        component["properties"] = sorted(component["properties"], key=lambda item: item["name"])
        merge_component(components, component)
    return list(components.values())


def action_components(root: Path) -> list[dict[str, Any]]:
    pattern = re.compile(r"^\s*uses:\s*([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)@([0-9a-fA-F]{40})(?:\s+#.*)?$")
    components: dict[str, dict[str, Any]] = {}
    for workflow in sorted((root / ".github" / "workflows").glob("*.y*ml")):
        for line in workflow.read_text(encoding="utf-8").splitlines():
            match = pattern.match(line)
            if match is None:
                continue
            name, sha = match.groups()
            owner = name.split("/", 1)[0]
            component = new_component(
                ecosystem="github",
                name=name,
                version=sha.lower(),
                component_type="library",
                license_expression="NOASSERTION",
                source="github-action",
                lock_status="github-commit",
                license_evidence="workflow action reference does not carry license metadata",
                direct="build-tool",
            )
            component["properties"].extend(
                [
                    {"name": "stitcher:action-owner", "value": owner},
                    {"name": "stitcher:lock-files", "value": workflow.relative_to(root).as_posix()},
                ]
            )
            component["properties"] = sorted(component["properties"], key=lambda item: item["name"])
            merge_component(components, component)
    return list(components.values())


def toolchain_components(root: Path) -> list[dict[str, Any]]:
    text = "\n".join(path.read_text(encoding="utf-8") for path in sorted((root / ".github" / "workflows").glob("*.y*ml")))
    declarations = {
        "rust": re.search(r"RUST_VERSION:\s*[\"']?([0-9]+\.[0-9]+\.[0-9]+)", text),
        "flutter": re.search(r"FLUTTER_VERSION:\s*[\"']?([0-9]+\.[0-9]+\.[0-9]+)", text),
        "android-ndk": re.search(r"ndk(?:Version|;)(?:[ =\"]+|\")([0-9]+\.[0-9]+\.[0-9]+)", text),
    }
    result: list[dict[str, Any]] = []
    for name, match in declarations.items():
        if not match:
            continue
        result.append(
            new_component(
                ecosystem="generic",
                name=name,
                version=match.group(1),
                component_type="framework",
                license_expression="NOASSERTION",
                source="workflow-toolchain-declaration",
                lock_status="toolchain-declaration",
                license_evidence="toolchain declaration has no license metadata",
                direct="build-tool",
            )
        )
    return result


def metadata_properties(commit_sha: str, source_date_epoch: int, flutter_version: str) -> list[dict[str, str]]:
    return [
        {"name": "stitcher:commit-sha", "value": commit_sha},
        {"name": "stitcher:flutter-version", "value": flutter_version},
        {"name": "stitcher:generator", "value": "packaging/generate_sbom.py"},
        {"name": "stitcher:schema", "value": "packaging/sbom_schema.json@1"},
        {"name": "stitcher:source-date-epoch", "value": str(source_date_epoch)},
    ]


def generate_document(root: Path, commit_sha: str, source_date_epoch: int, flutter_version: str) -> dict[str, Any]:
    if not SHA_PATTERN.fullmatch(commit_sha):
        raise ValueError("commit SHA must be exactly 40 lowercase hexadecimal characters")
    if source_date_epoch < 0:
        raise ValueError("source date epoch must be non-negative")
    if not VERSION_PATTERN.fullmatch(flutter_version):
        raise ValueError("Flutter version must be semantic numeric version")
    app_version = workspace_version((root / "Cargo.toml").read_text(encoding="utf-8"))
    components: dict[str, dict[str, Any]] = {}
    application = new_component(
        ecosystem="generic",
        name="cross-platform-stitch",
        version=app_version,
        component_type="application",
        license_expression="MIT",
        source="workspace",
        lock_status="workspace-path",
        license_evidence="LICENSE",
        direct="application",
    )
    merge_component(components, application)
    for collection in (cargo_components(root), pub_lock_components(root), gradle_components(root), action_components(root), toolchain_components(root)):
        for component in collection:
            merge_component(components, component)
    ordered = [components[key] for key in sorted(components)]
    unsigned = {
        "bomFormat": "CycloneDX",
        "specVersion": "1.5",
        "version": 1,
        "metadata": {
            "timestamp": datetime.fromtimestamp(source_date_epoch, timezone.utc).isoformat().replace("+00:00", "Z"),
            "component": application,
            "properties": metadata_properties(commit_sha, source_date_epoch, flutter_version),
        },
        "components": ordered,
    }
    serial_digest = hashlib.sha256(canonical_json(unsigned)).hexdigest()
    unsigned["serialNumber"] = "urn:uuid-" + serial_digest[:8] + "-" + serial_digest[8:12] + "-" + serial_digest[12:16] + "-" + serial_digest[16:20] + "-" + serial_digest[20:32]
    # The schema uses urn:uuid: (with a colon), not the historical typo above.
    unsigned["serialNumber"] = unsigned["serialNumber"].replace("urn:uuid-", "urn:uuid:", 1)
    return {key: unsigned[key] for key in ("bomFormat", "specVersion", "serialNumber", "version", "metadata", "components")}


def license_expressions(component: dict[str, Any]) -> list[str]:
    result: list[str] = []
    for choice in component.get("licenses", []):
        if not isinstance(choice, dict):
            continue
        if isinstance(choice.get("expression"), str):
            result.append(choice["expression"])
        elif isinstance(choice.get("license"), dict):
            license_value = choice["license"]
            result.extend(str(license_value[key]) for key in ("id", "name") if isinstance(license_value.get(key), str))
    return result


def validate_document(document: Any, policy: dict[str, Any] | None = None) -> list[str]:
    policy = policy or load_json(POLICY_PATH)
    errors: list[str] = []
    if not isinstance(document, dict):
        return ["SBOM must be a JSON object"]
    required_top = {"bomFormat", "specVersion", "serialNumber", "version", "metadata", "components"}
    if set(document) != required_top:
        errors.append("SBOM top-level fields must exactly match the checked-in schema")
    if document.get("bomFormat") != "CycloneDX" or document.get("specVersion") != "1.5" or document.get("version") != 1:
        errors.append("SBOM format/specVersion/version is not CycloneDX 1.5/version 1")
    if not isinstance(document.get("serialNumber"), str) or not re.fullmatch(r"urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", str(document.get("serialNumber"))):
        errors.append("SBOM serialNumber is malformed")
    metadata = document.get("metadata")
    if not isinstance(metadata, dict) or not isinstance(metadata.get("properties"), list):
        errors.append("SBOM metadata properties are missing")
    else:
        metadata_names = {item.get("name") for item in metadata["properties"] if isinstance(item, dict)}
        for required in ("stitcher:commit-sha", "stitcher:source-date-epoch", "stitcher:flutter-version"):
            if required not in metadata_names:
                errors.append(f"SBOM metadata is missing {required}")
    components = document.get("components")
    if not isinstance(components, list) or not components:
        errors.append("SBOM components must be a non-empty array")
        return errors
    refs: set[str] = set()
    purls: set[str] = set()
    allowed_licenses = set(policy.get("allowedLicenseIds", []))
    allowed_statuses = set(policy.get("allowedLockStatuses", []))
    required_noassertion = set(policy.get("noAssertionRequires", []))
    allowed_owners = set(policy.get("allowedActionOwners", []))
    for index, component in enumerate(components):
        label = f"component[{index}]"
        if not isinstance(component, dict):
            errors.append(f"{label} must be an object")
            continue
        for field in ("bom-ref", "type", "name", "version", "purl", "licenses", "properties"):
            if field not in component:
                errors.append(f"{label} is missing {field}")
        ref = component.get("bom-ref")
        if isinstance(ref, str):
            if ref in refs:
                errors.append(f"duplicate bom-ref: {ref}")
            refs.add(ref)
        purl_value = component.get("purl")
        if isinstance(purl_value, str):
            if purl_value in purls:
                errors.append(f"duplicate purl: {purl_value}")
            purls.add(purl_value)
        properties = component.get("properties")
        if not isinstance(properties, list):
            continue
        property_names: list[str] = []
        property_map: dict[str, str] = {}
        for prop in properties:
            if not isinstance(prop, dict) or not isinstance(prop.get("name"), str) or not isinstance(prop.get("value"), str):
                errors.append(f"{label} has a malformed property")
                continue
            name = prop["name"]
            property_names.append(name)
            property_map[name] = prop["value"]
            if any(token in name.lower() for token in policy.get("forbiddenComponentProperties", [])):
                errors.append(f"{label} contains forbidden property {name}")
        if len(property_names) != len(set(property_names)):
            errors.append(f"{label} contains duplicate properties")
        status = property_map.get("stitcher:lock-status")
        if status not in allowed_statuses:
            errors.append(f"{label} has an unknown lock status")
        expressions = license_expressions(component)
        if len(expressions) != 1:
            errors.append(f"{label} must contain exactly one license expression")
            continue
        expression = expressions[0]
        identifiers = set(re.findall(r"[A-Za-z0-9][A-Za-z0-9.+-]*", expression))
        identifiers -= {"AND", "OR", "WITH"}
        if not identifiers or not identifiers <= allowed_licenses:
            errors.append(f"{label} contains an unapproved license expression: {expression}")
        if expression == "NOASSERTION":
            missing = sorted(required_noassertion - set(property_map))
            if missing:
                errors.append(f"{label} NOASSERTION record is missing: {', '.join(missing)}")
        source = property_map.get("stitcher:source", "")
        if source == "github-action":
            owner = property_map.get("stitcher:action-owner", "")
            if owner not in allowed_owners:
                errors.append(f"{label} uses an unapproved GitHub Action owner: {owner}")
            version = component.get("version")
            if not isinstance(version, str) or not re.fullmatch(r"[0-9a-f]{40}", version):
                errors.append(f"{label} GitHub Action is not pinned by a lowercase commit SHA")
    if isinstance(components, list):
        for index, component in enumerate(components):
            for dependency in component.get("dependsOn", []) if isinstance(component, dict) else []:
                if dependency not in refs:
                    errors.append(f"component[{index}] depends on missing bom-ref: {dependency}")
    return sorted(set(errors))


def write_document(path: Path, document: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.tmp")
    temporary.write_bytes(canonical_json(document))
    temporary.replace(path)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--validate", type=Path)
    parser.add_argument("--commit-sha")
    parser.add_argument("--source-date-epoch", type=int)
    parser.add_argument("--flutter-version", default="3.44.7")
    args = parser.parse_args()
    if args.validate:
        try:
            document = load_json(args.validate)
            errors = validate_document(document)
        except (OSError, ValueError, json.JSONDecodeError) as exc:
            print(f"error: invalid SBOM: {exc}", file=sys.stderr)
            return 1
        if errors:
            for error in errors:
                print(f"error: {error}", file=sys.stderr)
            return 1
        print(f"Validated deterministic SBOM: {args.validate}")
        return 0
    root = args.root.resolve()
    try:
        commit_sha = (args.commit_sha or git_value(root, "rev-parse", "HEAD")).lower()
        source_date_epoch = args.source_date_epoch
        if source_date_epoch is None:
            source_date_epoch = int(git_value(root, "show", "--no-patch", "--format=%ct", commit_sha))
        document = generate_document(root, commit_sha, source_date_epoch, args.flutter_version)
        errors = validate_document(document)
        if errors:
            raise ValueError("generated SBOM failed validation: " + "; ".join(errors))
        if args.output is None:
            print(canonical_json(document).decode("utf-8"), end="")
        else:
            write_document(args.output, document)
            print(f"Wrote deterministic SBOM: {args.output}")
    except (OSError, ValueError, RuntimeError, json.JSONDecodeError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
