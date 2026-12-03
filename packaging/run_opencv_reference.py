#!/usr/bin/env python3
"""Run a bounded, optional OpenCV alignment reference check."""

from __future__ import annotations

import argparse
import importlib
import json
import math
import struct
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parent.parent
DEFAULT_FIXTURE = ROOT / "fixtures" / "opencv-reference" / "manifest.json"
SCHEMA_VERSION = 1
MAX_FIXTURE_BYTES = 4 * 1024 * 1024
MAX_PAIRS = 8
MAX_PIXELS = 512 * 512


def load_cv2() -> tuple[Any, Any] | None:
    try:
        cv2 = importlib.import_module("cv2")
        numpy = importlib.import_module("numpy")
    except ImportError:
        return None
    return cv2, numpy


def _receipt_base(fixture: Path, *, max_pixels: int, max_pairs: int) -> dict[str, Any]:
    try:
        fixture_name = fixture.resolve().relative_to(ROOT).as_posix()
    except ValueError:
        fixture_name = fixture.name
    return {
        "schemaVersion": SCHEMA_VERSION,
        "kind": "opencv_reference",
        "fixture": fixture_name,
        "limits": {"maxPixels": max_pixels, "maxPairs": max_pairs},
    }


def _failure(
    fixture: Path,
    reason: str,
    *,
    max_pixels: int,
    max_pairs: int,
) -> dict[str, Any]:
    receipt = _receipt_base(fixture, max_pixels=max_pixels, max_pairs=max_pairs)
    receipt.update({"status": "failed", "reason": reason})
    return receipt


def _probe_png(path: Path, *, max_pixels: int) -> tuple[int, int] | str:
    try:
        if path.stat().st_size > MAX_FIXTURE_BYTES:
            return f"fixture_too_large:{path.name}"
        with path.open("rb") as stream:
            header = stream.read(33)
    except OSError as error:
        return f"fixture_read_failed:{path.name}:{error}"
    if len(header) < 24 or header[:8] != b"\x89PNG\r\n\x1a\n" or header[12:16] != b"IHDR":
        return f"fixture_not_bounded_png:{path.name}"
    width, height = struct.unpack(">II", header[16:24])
    if width == 0 or height == 0:
        return f"fixture_invalid_dimensions:{path.name}"
    if width * height > max_pixels:
        return f"fixture_pixel_limit:{path.name}:{width}x{height}"
    return width, height


def _safe_fixture_path(root: Path, manifest: Path, value: object) -> Path | str:
    if not isinstance(value, str) or not value:
        return "fixture_path_missing"
    candidate = (manifest.parent / value).resolve()
    try:
        candidate.relative_to(root.resolve())
    except ValueError:
        return "fixture_path_escaped"
    return candidate


def _ncc(numpy: Any, first: Any, second: Any) -> float:
    first_flat = first.astype("float32").reshape(-1)
    second_flat = second.astype("float32").reshape(-1)
    first_centered = first_flat - first_flat.mean()
    second_centered = second_flat - second_flat.mean()
    denominator = math.sqrt(
        float((first_centered * first_centered).sum())
        * float((second_centered * second_centered).sum())
    )
    if denominator == 0:
        return 0.0
    return float((first_centered * second_centered).sum()) / denominator


def run_reference(
    fixture: Path = DEFAULT_FIXTURE,
    *,
    cv2_module: tuple[Any, Any] | None = None,
    max_pixels: int = MAX_PIXELS,
    max_pairs: int = MAX_PAIRS,
) -> dict[str, Any]:
    receipt = _receipt_base(fixture, max_pixels=max_pixels, max_pairs=max_pairs)
    try:
        manifest = json.loads(fixture.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        return _failure(
            fixture,
            f"manifest_read_failed:{error}",
            max_pixels=max_pixels,
            max_pairs=max_pairs,
        )
    if manifest.get("schemaVersion") != SCHEMA_VERSION:
        return _failure(
            fixture,
            "manifest_schema_mismatch",
            max_pixels=max_pixels,
            max_pairs=max_pairs,
        )
    pairs = manifest.get("pairs")
    if not isinstance(pairs, list) or not pairs or len(pairs) > max_pairs:
        return _failure(
            fixture,
            "pair_count_out_of_bounds",
            max_pixels=max_pixels,
            max_pairs=max_pairs,
        )
    tolerance = manifest.get("offsetTolerance")
    minimum_ncc = manifest.get("minimumNcc")
    if not isinstance(tolerance, (int, float)) or not isinstance(
        minimum_ncc, (int, float)
    ):
        return _failure(
            fixture,
            "manifest_thresholds_missing",
            max_pixels=max_pixels,
            max_pairs=max_pairs,
        )
    validated_pairs: list[tuple[int, Path, Path, int]] = []
    for index, pair in enumerate(pairs):
        if not isinstance(pair, dict):
            return _failure(
                fixture,
                f"pair_not_object:{index}",
                max_pixels=max_pixels,
                max_pairs=max_pairs,
            )
        above = _safe_fixture_path(ROOT, fixture, pair.get("above"))
        below = _safe_fixture_path(ROOT, fixture, pair.get("below"))
        if isinstance(above, str) or isinstance(below, str):
            return _failure(
                fixture,
                f"pair_path_invalid:{index}",
                max_pixels=max_pixels,
                max_pairs=max_pairs,
            )
        above_probe = _probe_png(above, max_pixels=max_pixels)
        below_probe = _probe_png(below, max_pixels=max_pixels)
        if isinstance(above_probe, str) or isinstance(below_probe, str):
            return _failure(
                fixture,
                f"{above_probe if isinstance(above_probe, str) else below_probe}",
                max_pixels=max_pixels,
                max_pairs=max_pairs,
            )
        expected = pair.get("expectedOffsetY")
        if not isinstance(expected, int) or expected <= 0:
            return _failure(
                fixture,
                f"expected_offset_invalid:{index}",
                max_pixels=max_pixels,
                max_pairs=max_pairs,
            )
        validated_pairs.append((index, above, below, expected))
    backend = cv2_module if cv2_module is not None else load_cv2()
    if backend is None:
        receipt.update({"status": "unavailable", "reason": "opencv_or_numpy_missing"})
        return receipt
    cv2, numpy = backend
    checks: list[dict[str, Any]] = []
    for index, above, below, expected in validated_pairs:
        first = cv2.imread(str(above), cv2.IMREAD_GRAYSCALE)
        second = cv2.imread(str(below), cv2.IMREAD_GRAYSCALE)
        if first is None or second is None:
            return _failure(
                fixture,
                f"image_decode_failed:{index}",
                max_pixels=max_pixels,
                max_pairs=max_pairs,
            )
        width = min(first.shape[1], second.shape[1])
        first = first[:, :width].astype("float32")
        second = second[:, :width].astype("float32")
        (shift_x, shift_y), response = cv2.phaseCorrelate(first, second)
        observed = -float(shift_y)
        rounded = int(round(observed))
        if rounded <= 0 or rounded >= min(first.shape[0], second.shape[0]):
            return _failure(
                fixture,
                f"phase_shift_out_of_bounds:{index}",
                max_pixels=max_pixels,
                max_pairs=max_pairs,
            )
        overlap_first = first[rounded:, :]
        overlap_second = second[: second.shape[0] - rounded, :]
        ncc = _ncc(numpy, overlap_first, overlap_second)
        checks.append(
            {
                "pair": index,
                "expectedOffsetY": expected,
                "observedOffsetY": observed,
                "phaseResponse": float(response),
                "ncc": ncc,
                "passed": abs(observed - expected) <= float(tolerance)
                and ncc >= float(minimum_ncc),
            }
        )
    receipt.update(
        {
            "status": "passed" if all(check["passed"] for check in checks) else "failed",
            "checks": checks,
        }
    )
    if receipt["status"] == "failed":
        receipt["reason"] = "alignment_threshold_failed"
    return receipt


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture", type=Path, default=DEFAULT_FIXTURE)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--max-pixels", type=int, default=MAX_PIXELS)
    args = parser.parse_args()
    receipt = run_reference(args.fixture, max_pixels=args.max_pixels)
    receipt["checkedAtUtc"] = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
    encoded = json.dumps(receipt, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    print(encoded)
    if args.output is not None:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(encoded + "\n", encoding="utf-8")
    return 1 if receipt["status"] == "failed" else 0


if __name__ == "__main__":
    raise SystemExit(main())
