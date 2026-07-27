# Fixtures

Test fixture directory for screenshot stitching verification.

## Categories

| Directory | Description |
|-----------|-------------|
| `ordinary-scrolls/` | Standard scrolling screenshots with typical overlap |
| `floating-controls/` | Screenshots with floating UI elements (X post button, PiP) |
| `liquid-glass/` | Translucent and refractive control backgrounds |
| `repeated-content/` | Screenshots with repeating patterns (tables, lists) |
| `patterned-backgrounds/` | Custom chat backgrounds, gradients |
| `expected/` | Expected stitched output for comparison |

## Format

Each fixture category directory contains:
- Screenshot PNG files numbered in order (e.g., `01.png`, `02.png`, `03.png`)
- A `manifest.json` describing expected alignment results
- `expectedSeamHashes` in each manifest records one SHA-256 digest for every
  adjacent automatic seam. The digest uses the versioned `stitch-seam-v1`+
  NUL domain tag, a little-endian point count, and little-endian IEEE-754
  coordinate bit patterns (with signed zero normalized). `fixture-gen --check`
  and `benchmark` both recompute these hashes and fail on drift.
- The `expected/` directory contains golden output files for format `{category}.png`

## Usage

```bash
stitch-cli stitch fixtures/ordinary-scrolls/ --output result.png
stitch-cli compare result.png fixtures/expected/ordinary-scrolls.png
stitch-cli benchmark fixtures/
```
