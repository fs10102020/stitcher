#!/usr/bin/env python3
"""Run the bounded physical-device Android memory receipt, if possible.

This wrapper intentionally treats an empty device list or emulator-only list as
typed unavailable evidence. It never boots an emulator, starts a parallel
build, or converts host memory into device memory. A physical run is delegated
to the checked-in FlutterDriver target and the resulting app-private receipt is
copied back through ``run-as``.
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent.parent
APP_ROOT = ROOT / "apps" / "stitcher"
DEFAULT_OUTPUT = ROOT / "target" / "android-memory-evidence"
PACKAGE_NAME = "com.stitcher.stitcher"
RECEIPT_PATH = "files/android-memory-evidence.json"
ALLOWED_UNAVAILABLE_REASONS = frozenset(
    {
        "adb_unavailable",
        "adb_probe_failed",
        "no_connected_device",
        "emulator_only",
    }
)


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def resolve_tool(name: str, env_name: str, candidates: list[Path]) -> str | None:
    configured = os.environ.get(env_name)
    if configured:
        return configured
    for candidate in candidates:
        if candidate.is_file() and candidate.stat().st_mode & 0o111:
            return str(candidate)
    return shutil.which(name)


def adb_candidates() -> list[Path]:
    candidates = [ROOT / ".tooling" / "android-sdk" / "platform-tools" / "adb"]
    for variable in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        value = os.environ.get(variable)
        if value:
            candidates.append(Path(value) / "platform-tools" / "adb")
    return candidates


def flutter_candidates() -> list[Path]:
    return [ROOT / ".tooling" / "flutter-sdk" / "flutter" / "bin" / "flutter"]


def run_command(
    executable: str,
    arguments: list[str],
    *,
    timeout: float,
    capture: bool = True,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [executable, *arguments],
        cwd=ROOT,
        text=True,
        capture_output=capture,
        timeout=timeout,
        check=False,
    )


def list_devices(adb: str) -> list[dict[str, str]]:
    result = run_command(adb, ["devices", "-l"], timeout=10)
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or "adb devices failed")
    devices: list[dict[str, str]] = []
    for line in result.stdout.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("List of devices"):
            continue
        fields = stripped.split()
        if len(fields) < 2:
            continue
        device = {"serial": fields[0], "state": fields[1]}
        for field in fields[2:]:
            if ":" in field:
                key, value = field.split(":", 1)
                device[key] = value
        devices.append(device)
    return devices


def read_device_properties(adb: str, serial: str) -> dict[str, str]:
    properties: dict[str, str] = {}
    for key in (
        "ro.kernel.qemu",
        "ro.build.fingerprint",
        "ro.product.model",
        "ro.product.name",
    ):
        result = run_command(
            adb,
            ["-s", serial, "shell", "getprop", key],
            timeout=10,
        )
        if result.returncode != 0:
            raise RuntimeError(
                f"adb getprop {key} failed for {serial}: "
                f"{result.stderr.strip()}"
            )
        properties[key] = result.stdout.strip()
    return properties


def is_emulator(properties: dict[str, str]) -> bool:
    if properties.get("ro.kernel.qemu") == "1":
        return True
    searchable = " ".join(
        properties.get(key, "").lower()
        for key in (
            "ro.build.fingerprint",
            "ro.product.model",
            "ro.product.name",
        )
    )
    return any(
        marker in searchable
        for marker in ("generic", "emulator", "sdk_gphone", "goldfish", "ranchu")
    )


def unavailable_receipt(
    reason: str,
    *,
    adb: str | None,
    devices: list[dict[str, Any]],
    detail: str | None = None,
) -> dict[str, Any]:
    if reason not in ALLOWED_UNAVAILABLE_REASONS:
        raise ValueError(f"unsupported unavailable reason: {reason}")
    receipt: dict[str, Any] = {
        "schemaVersion": 1,
        "kind": "android_memory_evidence",
        "status": "physical_device_unavailable",
        "reason": reason,
        "checkedAtUtc": utc_now(),
        "host": {
            "os": platform.system().lower(),
            "architecture": platform.machine(),
        },
        "adb": adb,
        "devices": devices,
        "workloads": [
            "long-output-png",
            "long-output-jpeg",
            "long-output-pdf",
            "long-output-sliced-png",
            "recording-sdr",
            "recording-pq",
            "recording-hlg",
        ],
    }
    if detail:
        receipt["detail"] = detail[:500]
    return receipt


def write_json(path: Path, value: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def run_physical_evidence(adb: str, serial: str, output: Path) -> int:
    flutter = resolve_tool("flutter", "STITCHER_FLUTTER", flutter_candidates())
    if flutter is None:
        raise RuntimeError("pinned Flutter executable is unavailable")
    output.mkdir(parents=True, exist_ok=True)
    log_path = output / "flutter-drive.log"
    timeout = min(
        max(float(os.environ.get("STITCHER_ANDROID_MEMORY_TIMEOUT_SECONDS", "1800")), 60),
        3600,
    )
    command = [
        "drive",
        "--driver=test_driver/android_memory_evidence_driver.dart",
        "--target=integration_test/android_memory_evidence_test.dart",
        "-d",
        serial,
        "--no-enable-impeller",
        "--dart-define=STITCHER_ANDROID_MEMORY_EVIDENCE=true",
    ]
    environment = os.environ.copy()
    environment["STITCHER_ANDROID_DEVICE_ID"] = serial
    environment["STITCHER_ANDROID_ADB"] = adb
    with log_path.open("w", encoding="utf-8") as log:
        log.write("$ " + " ".join([flutter, *command]) + "\n")
        log.flush()
        process = subprocess.Popen(
            [flutter, *command],
            cwd=APP_ROOT,
            stdout=log,
            stderr=subprocess.STDOUT,
            text=True,
            env=environment,
        )
        try:
            return_code = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=30)
            raise RuntimeError(f"Flutter memory evidence timed out; see {log_path}")
    if return_code != 0:
        raise RuntimeError(
            f"Flutter memory evidence failed with exit code {return_code}; see {log_path}"
        )
    result = run_command(
        adb,
        ["-s", serial, "shell", "run-as", PACKAGE_NAME, "cat", RECEIPT_PATH],
        timeout=30,
    )
    if result.returncode != 0:
        raise RuntimeError(
            f"device receipt was not readable through run-as: {result.stderr.strip()}"
        )
    receipt = json.loads(result.stdout)
    if not isinstance(receipt, dict) or receipt.get("status") != "complete":
        raise RuntimeError("device receipt did not report status=complete")
    receipt["hostCollectedAtUtc"] = utc_now()
    receipt["host"] = {
        "os": platform.system().lower(),
        "architecture": platform.machine(),
        "serial": serial,
    }
    receipt["physicalDeviceVerifiedByHost"] = True
    write_json(output / "physical-device-receipt.json", receipt)
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args(argv)
    output = args.output

    adb = resolve_tool("adb", "STITCHER_ANDROID_ADB", adb_candidates())
    if adb is None:
        write_json(
            output / "physical-device-unavailable.json",
            unavailable_receipt("adb_unavailable", adb=None, devices=[]),
        )
        return 0

    try:
        devices = list_devices(adb)
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        write_json(
            output / "physical-device-unavailable.json",
            unavailable_receipt(
                "adb_probe_failed",
                adb=adb,
                devices=[],
                detail=str(error),
            ),
        )
        return 0

    connected = [device for device in devices if device.get("state") == "device"]
    if not connected:
        write_json(
            output / "physical-device-unavailable.json",
            unavailable_receipt(
                "no_connected_device",
                adb=adb,
                devices=devices,
            ),
        )
        return 0

    requested_serial = os.environ.get("STITCHER_ANDROID_DEVICE_ID")
    selected = next(
        (device for device in connected if device["serial"] == requested_serial),
        connected[0] if requested_serial is None else None,
    )
    if selected is None:
        raise RuntimeError(f"requested Android device is not connected: {requested_serial}")

    try:
        properties = read_device_properties(adb, selected["serial"])
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        write_json(
            output / "physical-device-unavailable.json",
            unavailable_receipt(
                "adb_probe_failed",
                adb=adb,
                devices=devices,
                detail=str(error),
            ),
        )
        return 0
    selected.update(properties)
    selected["isEmulator"] = is_emulator(properties)
    if selected["isEmulator"]:
        write_json(
            output / "physical-device-unavailable.json",
            unavailable_receipt(
                "emulator_only",
                adb=adb,
                devices=devices,
                detail="Connected target is classified as an emulator; no physical claim is made.",
            ),
        )
        return 0

    return run_physical_evidence(adb, selected["serial"], output)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, RuntimeError, subprocess.TimeoutExpired, json.JSONDecodeError) as error:
        print(f"android memory evidence failed: {error}", file=sys.stderr)
        raise SystemExit(1) from error
