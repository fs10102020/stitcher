#!/usr/bin/env python3
"""Generate the color-management reference fixtures under fixtures/color-reference/.

The Rust color tests compare the product decode path against two independent
references:

* lcms2 via the `transicc` CLI (ICC matrix-shaper transforms), and
* FFmpeg `zscale` (libzimg) for the BT.2100 PQ/HLG transfer functions and the
  BT.2020 -> sRGB primaries matrix.

Every artifact in this directory is produced by this script from deterministic
inputs. Regenerate after changing the profile builder or the reference tools:

    python3 packaging/generate_color_reference.py

Requires: ffmpeg with zscale (libzimg), transicc (lcms2-utils), python3.
"""

import os
import struct
import subprocess
import sys
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "fixtures", "color-reference")


def png_rgb16(width: int, height: int, rows: bytes, extra: list) -> bytes:
    """Build an 8/16-bit RGB PNG with extra chunks (iCCP/cICP)."""
    bit_depth = 16 if len(rows) // (width * height) == 6 else 8
    ihdr = struct.pack(">IIBBBBB", width, height, bit_depth, 2, 0, 0, 0)
    out = b"\x89PNG\r\n\x1a\n"
    out += struct.pack(">I", len(ihdr)) + b"IHDR" + ihdr
    out += struct.pack(">I", zlib.crc32(b"IHDR" + ihdr) & 0xFFFFFFFF)
    for kind, data in extra:
        out += struct.pack(">I", len(data)) + kind + data
        out += struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    raw = b"".join(b"\x00" + rows[y * width * 6 : (y + 1) * width * 6] for y in range(height))
    compressed = zlib.compress(raw, 9)
    out += struct.pack(">I", len(compressed)) + b"IDAT" + compressed
    out += struct.pack(">I", zlib.crc32(b"IDAT" + compressed) & 0xFFFFFFFF)
    out += struct.pack(">I", 0) + b"IEND"
    out += struct.pack(">I", zlib.crc32(b"IEND") & 0xFFFFFFFF)
    return out


def cicp(primaries: int, transfer: int) -> bytes:
    return bytes([primaries, transfer, 0, 1])  # matrix 0, full range


def run(cmd: list, **kw) -> subprocess.CompletedProcess:
    print("+", " ".join(cmd))
    return subprocess.run(cmd, check=True, capture_output=True, **kw)


def zscale_reference(src_raw: str, dst_raw: str, transfer: str, primaries: str, matrix: str, vf: str, width: int) -> None:
    """Convert a raw rgb48be frame through FFmpeg zscale (libzimg).

    Frame color properties are attached with `setparams` because rawvideo
    carries no tags and zscale's `*in` parameters reject HDR transfers.
    `-frames:v 1` keeps the output a single frame.
    """
    run(
        [
            "ffmpeg", "-y", "-loglevel", "error",
            "-f", "rawvideo", "-pix_fmt", "rgb48be", "-s", f"{width}x1", "-r", "1",
            "-i", src_raw,
            "-vf", (
                f"setparams=color_trc={transfer}:color_primaries={primaries}:"
                f"colorspace={matrix},zscale={vf}"
            ),
            "-frames:v", "1",
            "-pix_fmt", "rgb48be", "-f", "rawvideo",
            dst_raw,
        ]
    )


def main() -> None:
    os.makedirs(OUT, exist_ok=True)

    # ---------------------------------------------------------------- PQ ramp
    # 256 neutral PQ codes (16-bit), tagged BT.2020 + PQ via cICP. FFmpeg
    # converts to linear light with zscale; zimg normalizes PQ so that 100
    # cd/m^2 maps to linear 1.0, so the Rust test compares
    # `pq_inverse_eotf(code) / 100` against the reference.
    codes = [round(i / 255 * 65535) for i in range(256)]
    rows = b"".join(struct.pack(">HHH", c, c, c) for c in codes)
    pq_png = png_rgb16(256, 1, rows, [(b"cICP", cicp(9, 16))])
    with open(os.path.join(OUT, "pq-ramp.png"), "wb") as f:
        f.write(pq_png)
    with open(os.path.join(OUT, "pq-ramp.raw"), "wb") as f:
        f.write(rows)

    zscale_reference(
        os.path.join(OUT, "pq-ramp.raw"),
        os.path.join(OUT, "pq-linear.raw"),
        transfer="smpte2084", primaries="bt2020", matrix="bt2020nc",
        vf="transfer=linear", width=256,
    )

    # ---------------------------------------------------------------- HLG ramp
    # Same neutral ramp under ARIB STD-B67, BT.2020 primaries. zimg applies
    # the BT.2100 display OOTF (gamma 1.2) and a 100-nit normalization, so the
    # Rust test inverts those before comparing the scene EOTF.
    zscale_reference(
        os.path.join(OUT, "pq-ramp.raw"),
        os.path.join(OUT, "hlg-linear.raw"),
        transfer="arib-std-b67", primaries="bt2020", matrix="bt2020nc",
        vf="transfer=linear", width=256,
    )

    # ------------------------------------------------- BT.2020 -> sRGB matrix
    # Linear-light BT.2020 patches converted to linear sRGB primaries; used to
    # validate the BT.2087 matrix independent of any transfer function.
    patches = [
        (0.30, 0.15, 0.05),  # mixed, fully in sRGB gamut
        (0.20, 0.05, 0.10),
        (0.10, 0.25, 0.08),
        (0.05, 0.08, 0.30),
        (0.50, 0.40, 0.35),  # near-white
        (0.00, 0.00, 0.00),
        (1.00, 1.00, 1.00),
        (0.75, 0.30, 0.30),
        (0.30, 0.75, 0.30),
        (0.30, 0.30, 0.75),
        (0.60, 0.10, 0.60),
        (0.10, 0.60, 0.60),
    ]
    linear_rows = b"".join(
        struct.pack(">HHH", *[max(0, min(65535, round(v * 65535))) for v in patch])
        for patch in patches
    )
    with open(os.path.join(OUT, "primaries-grid.raw"), "wb") as f:
        f.write(linear_rows)
    zscale_reference(
        os.path.join(OUT, "primaries-grid.raw"),
        os.path.join(OUT, "primaries-srgb-linear.raw"),
        transfer="linear", primaries="bt2020", matrix="bt2020nc",
        vf="primaries=bt709:matrix=bt709:transfer=linear",
        width=len(patches),
    )

    # ------------------------------------------------------------- ICC grid
    # A deterministic 8-bit RGB grid through the Adobe RGB profile, converted
    # with lcms2 transicc (relative colorimetric + black point compensation,
    # matching the product's tintbox transform settings). Most colors are
    # inside the sRGB gamut; a few saturated ones exercise clipping.
    grid = [
        (0, 0, 0), (255, 255, 255), (128, 128, 128),
        (200, 100, 50), (50, 100, 200), (220, 220, 220),
        (255, 60, 60), (60, 255, 60), (60, 60, 255),
        (255, 255, 60), (60, 255, 255), (255, 60, 255),
        (180, 180, 180), (90, 90, 90), (40, 40, 40),
        (150, 200, 250), (250, 150, 100), (100, 250, 150),
        (30, 60, 90), (200, 30, 90), (90, 200, 30),
        (160, 80, 240), (240, 160, 80), (80, 240, 160),
    ]
    profile = os.path.join(OUT, "adobe-rgb.icc")
    text = "\n".join(f"{r} {g} {b}" for r, g, b in grid)
    result = run(
        [
            "transicc", "-i", profile, "-o*sRGB", "-t", "1", "-b", "-n",
        ],
        input=text.encode(),
    )
    lines = result.stdout.decode().strip().splitlines()
    assert len(lines) == len(grid), f"expected {len(grid)} transicc rows, got {len(lines)}"
    with open(os.path.join(OUT, "icc-reference.txt"), "w") as f:
        for (r, g, b), row in zip(grid, lines):
            values = [round(float(v)) for v in row.split()]
            assert len(values) == 3, f"unexpected transicc row: {row!r}"
            f.write(f"{r} {g} {b} -> {values[0]} {values[1]} {values[2]}\n")

    # ------------------------------------------------------------ README.md
    readme = """# Color-management reference fixtures

Deterministic reference data for the `stitch_formats` color tests. Every file
here is generated by `packaging/generate_color_reference.py`:

| File | Reference tool | Validates |
| --- | --- | --- |
| `adobe-rgb.icc` | tintbox (product) writes it; `transicc` reads it | matrix-shaper ICC transform |
| `icc-reference.txt` | lcms2 `transicc -t 1 -b` | product ICC decode vs lcms2 |
| `pq-ramp.png` / `pq-ramp.raw` | — | deterministic PQ code ramp |
| `pq-linear.raw` | FFmpeg `zscale=transfer=linear` | BT.2100 PQ EOTF vs libzimg |
| `hlg-linear.raw` | FFmpeg `zscale=transfer=linear` | ARIB STD-B67 EOTF vs libzimg |
| `primaries-grid.raw` | — | linear BT.2020 patches |
| `primaries-srgb-linear.raw` | FFmpeg `zscale=primaries=bt709` | BT.2087 matrix vs libzimg |

Regenerate with `python3 packaging/generate_color_reference.py` after changing
the color pipeline or the reference tools.
"""
    with open(os.path.join(OUT, "README.md"), "w") as f:
        f.write(readme)

    print(f"wrote color reference fixtures to {OUT}")


if __name__ == "__main__":
    sys.exit(main())
