#!/usr/bin/env python3
"""Run an F-Droid command inside a network-denied bubblewrap namespace.

The wrapper is deliberately conservative.  It writes an unavailable receipt
instead of treating a missing fdroidserver installation as a passing build.
When a builder is present, the command runs with no network namespace, a
writeable repository bind, and failing proxy variables.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path


def receipt(status: str, reason: str | None, command: list[str], exit_code: int | None) -> dict[str, object]:
    return {
        "schemaVersion": 1,
        "kind": "fdroid_network_restricted_build",
        "checkedAtUtc": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
        "status": status,
        "reason": reason,
        "command": command,
        "networkNamespace": "bwrap --unshare-net" if shutil.which("bwrap") else None,
        "exitCode": exit_code,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path.cwd())
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--check-only", action="store_true")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args(argv)
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    builder = command[0] if command else "fdroid"
    if args.check_only and not command:
        command = [builder, "build", "packaging/fdroid/com.stitcher.stitcher.yml"]
    status = "unavailable"
    reason: str | None = None
    exit_code: int | None = None
    if shutil.which("bwrap") is None:
        reason = "bubblewrap_unavailable"
    elif shutil.which(builder) is None:
        reason = f"builder_unavailable:{builder}"
    elif not args.root.is_dir():
        reason = "repository_root_missing"
    else:
        wrapped = [
            "bwrap",
            "--die-with-parent",
            "--unshare-net",
            "--ro-bind",
            "/",
            "/",
            "--bind",
            str(args.root.resolve()),
            str(args.root.resolve()),
            "--dev",
            "/dev",
            "--proc",
            "/proc",
            "--tmpfs",
            "/tmp",
            "--setenv",
            "HTTP_PROXY",
            "http://127.0.0.1:9",
            "--setenv",
            "HTTPS_PROXY",
            "http://127.0.0.1:9",
            "--setenv",
            "ALL_PROXY",
            "http://127.0.0.1:9",
            "--chdir",
            str(args.root.resolve()),
            "--",
            *command,
        ]
        completed = subprocess.run(wrapped, cwd=args.root, check=False)
        exit_code = completed.returncode
        status = "passed" if exit_code == 0 else "failed"
        reason = None if status == "passed" else "builder_exit_nonzero"
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(
        json.dumps(receipt(status, reason, command, exit_code), indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(json.dumps(receipt(status, reason, command, exit_code), sort_keys=True))
    return 0 if status in {"passed", "unavailable"} else 1


if __name__ == "__main__":
    raise SystemExit(main())
