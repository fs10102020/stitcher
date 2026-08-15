#!/usr/bin/env python3
"""Check an extracted native package tree with a bounded-memory policy."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from artifact_content_policy import validate_tree_content


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--description", default="extracted package")
    parser.add_argument("--allow-executable", action="append", default=[])
    parser.add_argument("--shared-library-prefix", action="append", default=[])
    args = parser.parse_args(argv)
    if not args.root.is_dir():
        parser.error(f"extracted package directory does not exist: {args.root}")
    errors: list[str] = []
    validate_tree_content(
        args.root,
        errors,
        args.description,
        allowed_executables=args.allow_executable,
        shared_library_prefixes=args.shared_library_prefix,
    )
    if errors:
        for error in errors:
            print(f"error: {error}", file=sys.stderr)
        return 1
    print(f"Verified {args.description} content policy.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
