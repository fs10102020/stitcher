#!/usr/bin/env python3
"""Generate the deterministic tall PNG used by export-format journeys.

The image is deliberately taller than two 2,048-pixel export slices so the PDF
and sliced-PNG journeys prove page/slice boundaries and the final partial
segment. It is not a grouping benchmark category.

Run from any directory:

    python3 packaging/generate_export_format_fixture.py
"""

import struct
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUTPUT = ROOT / "fixtures" / "export-formats" / "tall-rgba.png"
WIDTH = 64
HEIGHT = 5000


def chunk(kind: bytes, payload: bytes) -> bytes:
    checksum = zlib.crc32(kind + payload) & 0xFFFFFFFF
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", checksum)


def main() -> None:
    rows = bytearray()
    for y in range(HEIGHT):
        rows.append(0)  # PNG filter: None
        band = (y // 125) % 8
        for x in range(WIDTH):
            rows.extend(
                (
                    (x * 3 + band * 19) % 256,
                    (band * 31) % 256,
                    (x * 5 + band * 17) % 256,
                    255,
                )
            )

    ihdr = struct.pack(">IIBBBBB", WIDTH, HEIGHT, 8, 6, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", ihdr)
    png += chunk(b"IDAT", zlib.compress(bytes(rows), 9))
    png += chunk(b"IEND", b"")

    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT.write_bytes(png)
    print(f"wrote {OUTPUT.relative_to(ROOT)} ({WIDTH}x{HEIGHT}, {len(png)} bytes)")


if __name__ == "__main__":
    main()
