# Fixtures

The fixture tree is the deterministic evidence set for the Rust grouping,
alignment, seam, and render pipeline. The grouping benchmark contains six
categories, 18 synthetic PNG sources, and one expected PNG output per category.
Standalone color and export-format references live beside that benchmark set.
The images and recordings are generated test data, not screenshots or
recordings supplied by users.

## Current Inventory

| Category | Evidence represented |
| --- | --- |
| `ordinary-scrolls/light` | Ordinary scroll with fixed header/footer |
| `ordinary-scrolls/dark` | Dark UI, status-bar time change, scrollbar |
| `floating-controls` | Fixed header, partial overlap, floating controls |
| `liquid-glass` | Translucent/refractive controls and partial overlap |
| `repeated-content` | Repeated rows; expected `reviewRecommended` joins |
| `patterned-backgrounds` | Custom background, out-of-order sources, mixed resolution |
| `color-reference` | Deterministic color-management references: lcms2 `transicc` ICC grid output, FFmpeg/zimg PQ/HLG EOTF and BT.2087 primaries data (see `color-reference/README.md` and `packaging/generate_color_reference.py`) |
| `codecs` | Deterministic tiny WebP and AVIF codec-boundary fixtures generated from `patterned-backgrounds/03.png` (see `codecs/README.md` and `packaging/generate_codec_fixtures.py`) |
| `export-formats` | A deterministic 64×5,000 RGBA source used by focused PNG/JPEG/WebP/PDF/sliced-PNG/mockup real-engine journeys (see `export-formats/README.md` and `packaging/generate_export_format_fixture.py`) |
| `annotations` | Shared document-pixel annotation contract with every annotation type (including `GenerativeRemoval`), non-zero crop, CJK text, effect halos, opaque redaction, and managed image overlay (see `annotations/README.md`) |
| `opencv-reference` | Optional non-production OpenCV phase-correlation/NCC comparison manifest reusing bounded patterned-scroll pairs (see `opencv-reference/README.md` and `packaging/run_opencv_reference.py`) |
| `video` | Three small, hashed 4-second recordings (`sdr-scroll.mp4`, `pq-scroll.mp4`, and `hlg-scroll.mp4`) with a forward scroll, pause, reverse scroll, and staged first-frame probes. The manifest pins sampling timestamps, codec/color metadata, cICP, and source offsets (see `packaging/generate_video_fixtures.py`) |

Each grouping benchmark category contains:

- `manifest.json` - the correctness contract
- `01.png`, `02.png`, and `03.png` - source images
- `expected/stitched.png` - the expected smart-vertical output

The manifest records the source order, expected grouping, alignment statuses,
offset tolerance, canonical automatic seam hashes, output comparison tolerance,
and scenario flags. `expectedSeamHashes` use the versioned `stitch-seam-v1`
encoding implemented by the CLI. The `flags` object describes why a fixture
exists; it is descriptive evidence, not a second expected-result mechanism.

## Correctness Gate

Run the lightweight manifest contract test before the engine benchmark:

```bash
python3 -m unittest discover -s fixtures -p 'test_*.py'
```

The deterministic engine gate is:

```bash
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 \
  cargo run --locked --bin stitch-cli -- benchmark fixtures/ --json
```

The command fails if a manifest cannot be loaded, an input or expected output
is missing, grouping differs, the order differs, a status or offset is wrong,
a seam hash changes, or the rendered output exceeds its manifest tolerance.
Quality gates run this correctness command without a timing baseline.

## Timing Evidence

`baseline.json` contains the correctness fields plus the schema-2 timing
summary. The release timing mode runs complete fixture passes serially, drops
the configured warm-up passes, and reports per-stage and total median, p90, p95,
and median absolute deviation (MAD). With `--cancel-probe`, cancellation is a
separate mid-render contract: only typed `Cancelled` probes contribute to its
latency distribution, and a cancelled render can never count as a successful
timed export.

The RSS fields come from Linux `/proc/self/status`: `VmRSS` before the run and
process-wide monotonic `VmHWM` after it. Per-category RSS values are diagnostic
high-water deltas, not isolated allocator ownership. Warm-up allocations remain
part of the process lifetime peak, which is called out in the JSON rather than
quietly presented as a per-sample number. Other operating systems may report
null RSS fields.

The ordinary correctness command is intentionally allowed to be a cheap
single-run debug invocation. It emits a timing object labelled `debug`, which
is not a release performance claim. Repeated timing is rejected unless the
binary is optimized and `--release-timing` is supplied:

```bash
CARGO_BUILD_JOBS=1 RAYON_NUM_THREADS=1 \
  cargo run --release --locked --bin stitch-cli -- benchmark fixtures/ --json \
    --release-timing --warmup-samples 2 --samples 7 \
    --cancel-probe --cancel-samples 5
```

`--baseline compare` uses the old two-sided `--baseline-tolerance` only for
historical schema-1 baselines. Schema-2 baselines use the explicit one-sided
`--max-regression` allowance across timing medians/tails, RSS, and cancellation
latency; MAD remains a reported stability diagnostic rather than a veto by
itself. The manual `.github/workflows/benchmark.yml` workflow runs this
comparison non-blocking and then uploads a refreshed candidate baseline.
Review correctness and timing independently on a stable runner; never replace
the committed baseline merely to conceal a regression or treat a laptop sample
as a cross-machine throughput claim.

To record a candidate baseline locally, use the same command with:

```bash
    --baseline save --baseline-path fixtures/baseline.json
```

Keep the exact command, toolchain, profile, warm-up count, sample count, and
host metadata with any performance discussion.

## Adding Evidence

1. Add a synthetic source set under a named category.
2. Add `manifest.json` with complete expected grouping, statuses, offsets, seam
   hashes, output path, tolerance, and scenario flags.
3. Add the expected output and run both correctness commands above.
4. Review the image output and keep the manifest and expected image in the same
   change.
5. Update `fixtures/test_manifests.py` and this inventory when the category set
   intentionally changes.

Do not add personal screenshots, recordings, proprietary app captures, or
secrets. Do not change timing fields, hashes, or codec metadata by hand. The
recording fixtures are checked with:

```bash
python3 packaging/generate_video_fixtures.py --check
```

The checker requires the locally installed `ffprobe` to agree with the
manifest. Regenerate only with the generator, then review the resulting
metadata and hashes. A fixture binary without an extraction, selector, and
cleanup oracle is not evidence.
