#!/usr/bin/env python3
"""Generate the tiny checked-in WebP/AVIF codec fixtures from a PNG source."""

from __future__ import annotations

import argparse
import hashlib
import shutil
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "fixtures" / "patterned-backgrounds" / "03.png"
OUTPUT = ROOT / "fixtures" / "codecs"


def _run(args: list[str]) -> None:
    subprocess.run(args, cwd=ROOT, check=True)


def generate() -> dict[str, str]:
    if shutil.which("ffmpeg") is None:
        raise RuntimeError("ffmpeg is required to generate codec fixtures")
    OUTPUT.mkdir(parents=True, exist_ok=True)
    _run(
        [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            "-y",
            "-i",
            str(SOURCE),
            "-frames:v",
            "1",
            "-c:v",
            "libwebp",
            "-lossless",
            "1",
            "-compression_level",
            "6",
            str(OUTPUT / "patterned-lossless.webp"),
        ]
    )
    _run(
        [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            "-y",
            "-i",
            str(SOURCE),
            "-frames:v",
            "1",
            "-c:v",
            "libaom-av1",
            "-still-picture",
            "1",
            "-crf",
            "0",
            "-cpu-used",
            "8",
            "-f",
            "avif",
            str(OUTPUT / "patterned-lossless.avif"),
        ]
    )
    return {
        path.name: hashlib.sha256(path.read_bytes()).hexdigest()
        for path in sorted(OUTPUT.iterdir())
        if path.suffix in {".webp", ".avif"}
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    if args.check:
        for name, expected in {
            "patterned-lossless.webp": "",
            "patterned-lossless.avif": "",
        }.items():
            path = OUTPUT / name
            if not path.is_file():
                raise SystemExit(f"missing codec fixture: {path}")
            print(f"{name} {path.stat().st_size} bytes {hashlib.sha256(path.read_bytes()).hexdigest()}")
        return 0
    for name, digest in generate().items():
        print(f"{name} {digest}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
