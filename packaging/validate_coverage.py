#!/usr/bin/env python3
"""Validate the repository's targeted, generated-code-free LCOV contract."""

from __future__ import annotations

import argparse
import fnmatch
import json
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_CONTRACT = ROOT / "packaging" / "coverage_contract.json"


@dataclass(frozen=True)
class LcovRecord:
    source: str
    lines_found: int
    lines_hit: int
    branches_found: int
    branches_hit: int

    @property
    def line_percent(self) -> float:
        return _percent(self.lines_hit, self.lines_found)

    @property
    def branch_percent(self) -> float:
        return _percent(self.branches_hit, self.branches_found)


def _percent(hit: int, found: int) -> float:
    return 100.0 if found == 0 else hit * 100.0 / found


def _canonical_source(
    source: str,
    report: Path,
    root: Path = ROOT,
    source_root: Path | None = None,
) -> str:
    source_path = Path(source)
    if not source_path.is_absolute():
        source_path = (source_root or report.parent) / source_path
    try:
        return source_path.resolve().relative_to(root).as_posix()
    except ValueError:
        return source_path.resolve().as_posix()


def parse_lcov(path: Path) -> dict[str, LcovRecord]:
    records: dict[str, LcovRecord] = {}
    current_source: str | None = None
    lines_found = lines_hit = branches_found = branches_hit = 0

    def finish() -> None:
        nonlocal current_source, lines_found, lines_hit
        nonlocal branches_found, branches_hit
        if current_source is not None:
            records[current_source] = LcovRecord(
                current_source,
                lines_found,
                lines_hit,
                branches_found,
                branches_hit,
            )
        current_source = None
        lines_found = lines_hit = branches_found = branches_hit = 0

    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if line.startswith("SF:"):
            finish()
            current_source = line[3:]
        elif line.startswith("DA:"):
            _, payload = line.split(":", 1)
            _, hits, *_ = payload.split(",")
            lines_found += 1
            lines_hit += int(int(hits) > 0)
        elif line.startswith("BRDA:"):
            _, payload = line.split(":", 1)
            hits = payload.rsplit(",", 1)[-1]
            branches_found += 1
            branches_hit += int(hits not in {"0", "-"})
        elif line == "end_of_record":
            finish()
    finish()
    return records


def _is_generated(source: str, patterns: list[str]) -> bool:
    return any(fnmatch.fnmatch(source, pattern) for pattern in patterns)


def validate_contract(contract_path: Path, root: Path = ROOT) -> list[str]:
    contract: dict[str, Any] = json.loads(contract_path.read_text(encoding="utf-8"))
    if contract.get("schemaVersion") != 1:
        return ["coverage contract schemaVersion must be 1"]

    errors: list[str] = []
    generated_patterns = [str(pattern) for pattern in contract["generatedExcludes"]]
    for report_spec in contract["reports"]:
        report_path = root / str(report_spec["path"])
        if not report_path.is_file():
            errors.append(
                f"{report_spec['name']}: missing LCOV report {report_path.relative_to(root)}"
            )
            continue
        source_root = root / str(report_spec.get("sourceRoot", "."))
        records = {
            _canonical_source(source, report_path, root, source_root): record
            for source, record in parse_lcov(report_path).items()
        }
        for target in report_spec["targets"]:
            source = str(target["source"])
            if _is_generated(source, generated_patterns):
                errors.append(f"{report_spec['name']}: target is generated: {source}")
                continue
            record = records.get(source)
            if record is None:
                errors.append(f"{report_spec['name']}: target missing from LCOV: {source}")
                continue
            minimum_line = float(target["line"])
            if record.line_percent + 1e-9 < minimum_line:
                errors.append(
                    f"{report_spec['name']}: {source} line coverage "
                    f"{record.line_percent:.2f}% < {minimum_line:.2f}%"
                )
            if "branch" in target:
                if record.branches_found == 0:
                    errors.append(
                        f"{report_spec['name']}: {source} has no branch records"
                    )
                else:
                    minimum_branch = float(target["branch"])
                    if record.branch_percent + 1e-9 < minimum_branch:
                        errors.append(
                            f"{report_spec['name']}: {source} branch coverage "
                            f"{record.branch_percent:.2f}% < {minimum_branch:.2f}%"
                        )
        generated_in_report = sorted(
            source for source in records if _is_generated(source, generated_patterns)
        )
        if generated_in_report:
            print(
                f"{report_spec['name']}: excluded {len(generated_in_report)} generated LCOV records"
            )
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--contract",
        type=Path,
        default=DEFAULT_CONTRACT,
        help="coverage contract JSON path",
    )
    args = parser.parse_args(argv)
    errors = validate_contract(args.contract.resolve())
    if errors:
        for error in errors:
            print(f"ERROR: {error}", file=sys.stderr)
        return 1
    print("Targeted coverage contract passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
