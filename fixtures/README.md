# Fixtures

The fixture tree is the deterministic evidence set for the Rust grouping,
alignment, seam, and render pipeline. The grouping benchmark contains six
categories, 18 synthetic PNG sources, and one expected PNG output per category.
Standalone color and export-format references live beside that benchmark set.
The images are generated test data, not screenshots supplied by users.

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
| `export-formats` | A deterministic 64×5,000 RGBA source used by focused PNG/JPEG/PDF/sliced-PNG real-engine journeys (see `export-formats/README.md` and `packaging/generate_export_format_fixture.py`) |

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

`baseline.json` contains the same correctness fields plus elapsed-time samples.
Elapsed time is noisy because these small fixtures include process, decoder,
and FFT-planner warm-up. The current CLI exposes only a single-run,
two-sided relative `--baseline-tolerance`; it does not expose repeated samples,
percentiles, a one-sided regression threshold, or a statistical test.

For that reason, baseline comparison is advisory and is not a PR or release
gate. The manual `.github/workflows/benchmark.yml` workflow compares the
committed baseline with `--baseline compare --baseline-tolerance 0.50` using a
non-blocking step, then produces a candidate baseline artifact. Review timing
changes on a stable runner and do not overwrite the committed baseline merely
to hide a regression.

To record a candidate baseline locally:

```bash
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 \
  cargo run --locked --bin stitch-cli -- benchmark fixtures/ \
    --baseline save --baseline-path fixtures/baseline.json
```

Review the correctness fields and timing fields separately before replacing the
committed file. Do not use timing values as a cross-machine performance claim.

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
secrets. Do not change timing fields by hand. There is no checked-in recording
or HDR video fixture yet; that remains a coverage gap, not a passing
placeholder. Add such evidence only with real inputs, expected outputs, and a
runnable test path.
