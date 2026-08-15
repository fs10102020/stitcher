#!/usr/bin/env python3
"""Validate the repository-controlled release signer and review policy."""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ALLOWLIST = ROOT / "packaging" / "signing-keys" / "RELEASE_SIGNERS"
FINGERPRINT = re.compile(r"fingerprint:([0-9A-Fa-f]{40}(?:[0-9A-Fa-f]{24})?)\Z")


def signer_entries(path: Path = ALLOWLIST) -> tuple[list[str], bool]:
    entries: list[str] = []
    pending = False
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.split("#", maxsplit=1)[0].strip()
        if not line:
            continue
        if line == "status: pending":
            if pending:
                raise ValueError("signer allowlist contains duplicate pending status")
            pending = True
            continue
        if line.startswith("email:"):
            raise ValueError("email signer entries are forbidden; use full fingerprints")
        if not FINGERPRINT.fullmatch(line):
            raise ValueError(
                "signer entries must be fingerprint:<40-or-64-hex> or status: pending"
            )
        entries.append(line.removeprefix("fingerprint:").upper())
    if pending and entries:
        raise ValueError("pending signer status cannot be combined with identities")
    if len(entries) != len(set(entries)):
        raise ValueError("signer fingerprints must be unique")
    if not entries and not pending:
        raise ValueError("signer allowlist must contain an enrolled fingerprint or status: pending")
    return entries, pending


def validate(*, require_enrolled: bool, path: Path = ALLOWLIST) -> int:
    try:
        entries, pending = signer_entries(path)
    except (OSError, ValueError) as error:
        print(f"signing policy invalid: {error}", file=sys.stderr)
        return 1
    if require_enrolled and pending:
        print(
            "production signing is blocked: no exact release signer fingerprint "
            "has been enrolled in packaging/signing-keys/RELEASE_SIGNERS",
            file=sys.stderr,
        )
        return 1
    if pending:
        print("release signer enrollment is pending; production tags remain blocked")
    else:
        print(f"release signer policy is fingerprint-only ({len(entries)} identity/identities)")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--require-enrolled", action="store_true")
    parser.add_argument("--allowlist", type=Path, default=ALLOWLIST)
    args = parser.parse_args(argv)
    return validate(require_enrolled=args.require_enrolled, path=args.allowlist)


if __name__ == "__main__":
    raise SystemExit(main())
