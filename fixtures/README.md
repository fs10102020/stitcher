# Fixtures

Six deterministic fixture categories used by `stitch-cli benchmark fixtures/`.

Each category contains:
- `manifest.json` — expected grouping order, alignment statuses, offsets, seam hashes
- `expected/stitched.png` — the expected output image
- 3 synthetic PNG screenshots

## Categories

| Category | Description |
|----------|-------------|
| ordinary-scrolls/light | Standard scrolling with light interface |
| ordinary-scrolls/dark | Standard scrolling with dark interface |
| floating-controls | X floating post button and PiP indicator |
| liquid-glass | Translucent and refractive UI controls |
| repeated-content | Repeated table rows (expected reviewRecommended) |
| patterned-backgrounds | Custom chat backgrounds, out-of-order, mixed resolution |

## Usage

    stitch-cli benchmark fixtures/
    stitch-cli benchmark fixtures/ --json
    stitch-cli benchmark fixtures/ --baseline save
    stitch-cli benchmark fixtures/ --baseline compare --baseline-tolerance 0.02
