#!/usr/bin/env python3
"""Generate the deterministic recording fixtures used by video evidence.

The source frames are generated in a temporary directory and encoded with the
host FFmpeg. The encoded recordings are intentionally small, but they contain
one forward scroll, a pause, and a reverse scroll so the real desktop staging
and Rust selector exercise the same boundaries as the product contract.

Run from any directory:

    python3 packaging/generate_video_fixtures.py
    python3 packaging/generate_video_fixtures.py --check

Generation is pinned by the manifest's tool versions and SHA-256 values. The
checker never regenerates or rewrites committed media.
"""

from __future__ import annotations

import argparse
import binascii
import hashlib
import json
import math
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parent.parent
OUTPUT_DIR = ROOT / "fixtures" / "video"
PROBE_DIR = OUTPUT_DIR / "probes"
MANIFEST_PATH = OUTPUT_DIR / "manifest.json"
WIDTH = 128
HEIGHT = 96
DOCUMENT_HEIGHT = 136
FRAME_RATE = 10
FRAME_COUNT = 40
VIDEO_DURATION_MS = FRAME_COUNT * 1000 // FRAME_RATE
OFFSETS = (
    list(range(0, 42, 6))
    + [40] * 3
    + [40] * 12
    + list(range(24, -4, -4))
    + [0] * 11
)
TRANSFERS = {
    "sdr": None,
    "pq": (16, "smpte2084"),
    "hlg": (18, "arib-std-b67"),
}
EXPECTED_SELECTED_FRAME_INDICES = [0, 1, 2, 3, 9, 10, 11]
EXPECTED_SEGMENTS = [
    {"direction": "forward", "frameIndices": [0, 1, 2, 3]},
    {"direction": "reverse", "frameIndices": [3, 9, 10, 11]},
]
EXPECTED_BOUNDARY_KINDS = ["pause", "directionChange", "pause"]
EXPECTED_TONE_MAPPED_PROBE_RGB = {
    "pq": [99, 185, 187],
    "hlg": [99, 184, 185],
}


def png_chunk(kind: bytes, payload: bytes) -> bytes:
    checksum = binascii.crc32(kind + payload) & 0xFFFFFFFF
    return (
        struct.pack(">I", len(payload))
        + kind
        + payload
        + struct.pack(">I", checksum)
    )


def scene_value(x: int, y: int, channel: int) -> float:
    """Return a stable, non-uniform scene-light sample in 0..1."""

    value = (
        x * 747796405
        + y * 2891336453
        + channel * 2654435761
    ) & 0xFFFFFFFF
    value ^= value >> 16
    value = (value * 2246822519) & 0xFFFFFFFF
    value ^= value >> 13
    return 0.015 + ((value % 985) / 1000.0) * 0.92


def pq_code(scene: float) -> int:
    """Encode scene light as a 16-bit SMPTE ST 2084 code value."""

    m1 = 2610.0 / 16384.0
    m2 = 2523.0 / 4096.0 * 128.0
    c1 = 3424.0 / 4096.0
    c2 = 2413.0 / 4096.0 * 32.0
    c3 = 2392.0 / 4096.0 * 32.0
    luminance = max(0.0, min(1.0, scene)) * 1000.0 / 10000.0
    powered = luminance**m1
    code = ((c1 + c2 * powered) / (1.0 + c3 * powered)) ** m2
    return round(max(0.0, min(1.0, code)) * 65535.0)


def hlg_code(scene: float) -> int:
    """Encode relative scene light as a 16-bit ARIB STD-B67 code value."""

    a = 0.17883277
    b = 1.0 - 4.0 * a
    c = 0.55991073
    if scene <= 1.0 / 12.0:
        code = math.sqrt(3.0 * scene)
    else:
        code = a * math.log(12.0 * scene - b) + c
    return round(max(0.0, min(1.0, code)) * 65535.0)


def write_frame(path: Path, offset: int, transfer: str | None) -> None:
    bit_depth = 8 if transfer is None else 16
    row_bytes = bytearray()
    for y in range(HEIGHT):
        row_bytes.append(0)  # PNG filter: None
        document_y = offset + y
        for x in range(WIDTH):
            values = [scene_value(x, document_y, channel) for channel in range(3)]
            if transfer is None:
                row_bytes.extend(round(value * 255.0) for value in values)
            else:
                encoder = pq_code if transfer == "pq" else hlg_code
                for value in values:
                    row_bytes.extend(struct.pack(">H", encoder(value)))

    color_type = 2  # RGB; alpha is added by the product decoder.
    header = struct.pack(">IIBBBBB", WIDTH, HEIGHT, bit_depth, color_type, 0, 0, 0)
    payload = b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", header)
    if transfer is not None:
        transfer_code = TRANSFERS[transfer][0]
        payload += png_chunk(b"cICP", bytes((9, transfer_code, 0, 1)))
    payload += png_chunk(b"IDAT", zlib_compress(bytes(row_bytes)))
    payload += png_chunk(b"IEND", b"")
    path.write_bytes(payload)


def zlib_compress(value: bytes) -> bytes:
    import zlib

    return zlib.compress(value, 9)


def run(command: list[str], *, capture: bool = False) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        command,
        cwd=ROOT,
        check=True,
        text=True,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
    )


def tool_version(executable: str) -> str:
    result = run([executable, "-version"], capture=True)
    first_line = result.stdout.splitlines()[0]
    return first_line.strip()


def encode_fixture(transfer: str, source_directory: Path, destination: Path) -> None:
    input_pattern = str(source_directory / "frame-%04d.png")
    command = [
        "ffmpeg",
        "-hide_banner",
        "-loglevel",
        "error",
        "-y",
        "-framerate",
        str(FRAME_RATE),
        "-i",
        input_pattern,
        "-frames:v",
        str(FRAME_COUNT),
        "-an",
    ]
    if transfer == "sdr":
        command += [
            "-c:v",
            "libx264",
            "-preset",
            "medium",
            "-crf",
            "0",
            "-pix_fmt",
            "yuv420p",
            "-color_primaries",
            "bt709",
            "-color_trc",
            "iec61966-2-1",
            "-colorspace",
            "bt709",
        ]
    else:
        transfer_name = TRANSFERS[transfer][1]
        command += [
            "-vf",
            "format=yuv420p10le",
            "-c:v",
            "libx265",
            "-preset",
            "medium",
            "-x265-params",
            "log-level=error:lossless=1",
            "-pix_fmt",
            "yuv420p10le",
            "-color_primaries",
            "bt2020",
            "-color_trc",
            transfer_name,
            "-colorspace",
            "bt2020nc",
            "-tag:v",
            "hvc1",
        ]
    command += ["-movflags", "+faststart", str(destination)]
    run(command)


def stage_probe(transfer: str, source: Path, destination: Path) -> None:
    """Stage the first frame with the exact color path used by the adapter."""

    arguments = [
        "ffmpeg",
        "-hide_banner",
        "-loglevel",
        "error",
        "-nostdin",
        "-y",
        "-i",
        str(source),
        "-an",
        "-sn",
        "-dn",
        "-vf",
        "fps=4.00000000,format=rgb24"
        if transfer == "sdr"
        else "fps=4.00000000,format=rgb48be",
        "-frames:v",
        "1",
    ]
    if transfer != "sdr":
        arguments += [
            "-color_primaries",
            "bt2020",
            "-color_trc",
            TRANSFERS[transfer][1],
            "-colorspace",
            "bt2020nc",
        ]
    arguments.append(str(destination))
    run(arguments)


def probe(path: Path) -> dict[str, Any]:
    result = run(
        [
            "ffprobe",
            "-v",
            "error",
            "-show_entries",
            "format=duration:stream=codec_name,width,height,nb_frames,r_frame_rate,pix_fmt,color_primaries,color_transfer,color_space",
            "-of",
            "json",
            str(path),
        ],
        capture=True,
    )
    return json.loads(result.stdout)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sampled_timestamps(duration_ms: int) -> list[int]:
    count = min(120, max(2, math.ceil(duration_ms / 250) + 1))
    rate = (count - 1) * 1000.0 / duration_ms
    return [
        min(duration_ms - 1, round(index * 1000.0 / rate))
        for index in range(count)
    ]


def png_chunks(path: Path) -> list[tuple[bytes, bytes]]:
    payload = path.read_bytes()
    if not payload.startswith(b"\x89PNG\r\n\x1a\n"):
        raise SystemExit(f"{path.name}: invalid PNG signature")
    chunks: list[tuple[bytes, bytes]] = []
    cursor = 8
    while cursor + 12 <= len(payload):
        length = struct.unpack(">I", payload[cursor : cursor + 4])[0]
        kind = payload[cursor + 4 : cursor + 8]
        start = cursor + 8
        end = start + length
        if end + 4 > len(payload):
            raise SystemExit(f"{path.name}: truncated PNG chunk")
        chunks.append((kind, payload[start:end]))
        cursor = end + 4
        if kind == b"IEND":
            break
    return chunks


def probe_png_bit_depth(path: Path) -> int:
    for kind, payload in png_chunks(path):
        if kind == b"IHDR":
            return payload[8]
    raise SystemExit(f"{path.name}: PNG has no IHDR")


def probe_png_cicp(path: Path) -> list[int] | None:
    for kind, payload in png_chunks(path):
        if kind == b"cICP":
            return list(payload)
    return None


def build_manifest() -> dict[str, Any]:
    fixtures = []
    for transfer in TRANSFERS:
        path = OUTPUT_DIR / f"{transfer}-scroll.mp4"
        probe_path = PROBE_DIR / f"{transfer}-first.png"
        metadata = probe(path)
        stream = next(
            stream for stream in metadata["streams"] if stream.get("codec_name")
        )
        duration_ms = round(float(metadata["format"]["duration"]) * 1000.0)
        fixtures.append(
            {
                "id": transfer,
                "file": path.name,
                "sha256": sha256(path),
                "width": stream["width"],
                "height": stream["height"],
                "durationMs": duration_ms,
                "frameRate": stream["r_frame_rate"],
                "codec": stream["codec_name"],
                "pixelFormat": stream["pix_fmt"],
                "colorPrimaries": stream.get("color_primaries"),
                "colorTransfer": stream.get("color_transfer"),
                "colorSpace": stream.get("color_space"),
                "probeFile": f"probes/{probe_path.name}",
                "probeSha256": sha256(probe_path),
                "probeBitDepth": probe_png_bit_depth(probe_path),
                "probeCicp": probe_png_cicp(probe_path),
                "sampledTimestampsMs": sampled_timestamps(duration_ms),
                "sourceOffsets": OFFSETS,
                "expectedDirectionChange": {
                    "fromOffset": 40,
                    "toOffset": 24,
                },
                "expectedSelectedFrameIndices": EXPECTED_SELECTED_FRAME_INDICES,
                "expectedSegments": EXPECTED_SEGMENTS,
                "expectedBoundaryKinds": EXPECTED_BOUNDARY_KINDS,
                "toneMappedProbe": {
                    "sourceCodeDescription": "first-frame pixel (64,48), generated from a deterministic scene-light sample",
                    "requiresCicp": transfer != "sdr",
                    "expectedSrgbPixel": EXPECTED_TONE_MAPPED_PROBE_RGB.get(transfer),
                },
            }
        )
    return {
        "schemaVersion": 1,
        "generator": {
            "command": "python3 packaging/generate_video_fixtures.py",
            "ffmpeg": tool_version("ffmpeg"),
            "ffprobe": tool_version("ffprobe"),
            "frameSize": [WIDTH, HEIGHT],
            "sourceFrameRate": FRAME_RATE,
            "sourceFrameCount": FRAME_COUNT,
            "sourceOffsets": OFFSETS,
        },
        "fixtures": fixtures,
    }


def check_manifest() -> None:
    manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    if manifest.get("schemaVersion") != 1:
        raise SystemExit("video fixture manifest schemaVersion must be 1")
    for fixture in manifest["fixtures"]:
        path = OUTPUT_DIR / fixture["file"]
        if not path.is_file():
            raise SystemExit(f"missing video fixture: {path}")
        actual = sha256(path)
        if actual != fixture["sha256"]:
            raise SystemExit(
                f"{path.name}: SHA-256 changed; expected {fixture['sha256']}, got {actual}"
            )
        probe_path = OUTPUT_DIR / fixture["probeFile"]
        if not probe_path.is_file():
            raise SystemExit(f"missing staged probe: {probe_path}")
        probe_digest = sha256(probe_path)
        if probe_digest != fixture["probeSha256"]:
            raise SystemExit(
                f"{probe_path.name}: SHA-256 changed; expected {fixture['probeSha256']}, got {probe_digest}"
            )
        if probe_png_bit_depth(probe_path) != fixture["probeBitDepth"]:
            raise SystemExit(f"{probe_path.name}: PNG bit depth changed")
        if probe_png_cicp(probe_path) != fixture["probeCicp"]:
            raise SystemExit(f"{probe_path.name}: PNG cICP metadata changed")
        metadata = probe(path)
        stream = next(
            stream for stream in metadata["streams"] if stream.get("codec_name")
        )
        expected = {
            "width": stream["width"],
            "height": stream["height"],
            "frameRate": stream["r_frame_rate"],
            "codec": stream["codec_name"],
            "pixelFormat": stream["pix_fmt"],
            "colorPrimaries": stream.get("color_primaries"),
            "colorTransfer": stream.get("color_transfer"),
            "colorSpace": stream.get("color_space"),
        }
        actual_metadata = {
            key: fixture[key]
            for key in expected
        }
        if actual_metadata != expected:
            raise SystemExit(
                f"{path.name}: ffprobe metadata changed; expected {actual_metadata}, got {expected}"
            )
        duration_ms = round(float(metadata["format"]["duration"]) * 1000.0)
        if duration_ms != fixture["durationMs"]:
            raise SystemExit(
                f"{path.name}: duration changed; expected {fixture['durationMs']}, got {duration_ms}"
            )
        if fixture["sampledTimestampsMs"] != sampled_timestamps(duration_ms):
            raise SystemExit(f"{path.name}: sampled timestamp contract is stale")
    print(f"checked {len(manifest['fixtures'])} video fixtures")


def generate() -> None:
    for executable in ("ffmpeg", "ffprobe"):
        if shutil.which(executable) is None:
            raise SystemExit(f"{executable} is required to generate video fixtures")
    OUTPUT_DIR.mkdir(parents=True, exist_ok=True)
    PROBE_DIR.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="stitcher-video-fixtures-") as temporary:
        temporary_root = Path(temporary)
        for transfer in TRANSFERS:
            source_directory = temporary_root / transfer
            source_directory.mkdir()
            for index, offset in enumerate(OFFSETS, start=1):
                write_frame(
                    source_directory / f"frame-{index:04d}.png",
                    offset,
                    None if transfer == "sdr" else transfer,
                )
            destination = OUTPUT_DIR / f"{transfer}-scroll.mp4"
            encode_fixture(transfer, source_directory, destination)
            stage_probe(transfer, destination, PROBE_DIR / f"{transfer}-first.png")
    MANIFEST_PATH.write_text(
        json.dumps(build_manifest(), indent=2) + "\n",
        encoding="utf-8",
    )
    check_manifest()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--check",
        action="store_true",
        help="verify committed media and metadata without regenerating it",
    )
    args = parser.parse_args()
    if args.check:
        check_manifest()
    else:
        generate()


if __name__ == "__main__":
    main()
