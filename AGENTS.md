# AGENTS.md — Cross-Platform Stitch

## Architecture

```
Flutter (UI/product) ← JSON bridge → Rust (all full-resolution image ops)
stitch_cli (CLI)     ← Rust engine (same crates, no bridge)
```

- **Rust owns all image data.** Full-resolution buffers never cross Dart/Rust boundary.
- **Flutter only renders previews** (bounded to 4096px max dimension).
- **Platform adapters** handle MediaStore / XDG / file dialogs — no `Platform.isAndroid` checks in feature code.
- **CLI is a first-class app** — develop the engine without Flutter.

## Key boundary rules

- Rust crates never call Flutter, never receive Android content URIs or Windows shell objects.
- `stitch_core` has no knowledge of Flutter, Android, or file dialogs.
- `stitch_bridge` is the only crate that may depend on `flutter_rust_bridge`.
- Flutter reaches it through `apps/stitcher/lib/bridge/stitch_engine_gateway.dart`; generated Dart and Rust bridge sources are committed.

## Commands

```bash
cargo build --workspace          # builds all 5 Rust crates + CLI
cargo test --workspace           # 130 tests
cargo run --bin stitch-cli -- --help

# Useful CLI subcommands
stitch-cli inspect shot-01.png shot-02.png
stitch-cli group screenshots/
stitch-cli stitch screenshots/ --output result.png
stitch-cli align above.png below.png --json
stitch-cli sweep above.png below.png --json
stitch-cli render my_project --output result.png
stitch-cli project create *.png --output my_project
stitch-cli project load my_project
stitch-cli project info my_project
stitch-cli project validate my_project
stitch-cli project recover my_project
stitch-cli benchmark fixtures/
stitch-cli compare actual.png expected.png
```

Flutter is wired to Rust through `FrbStitchEngineGateway`. The CLI remains the fastest path for engine development, while Flutter analysis, tests, and Linux/Windows/Android builds run in CI.

## Crate map

| Crate | Purpose | Depends on |
|-------|---------|------------|
| `stitch_core` | Alignment, grouping, seams, floating UI detection, project document | `image`, `rustfft`, `rayon` |
| `stitch_formats` | Image decode, streaming PDF, sliced export | `image`, `png`, `stitch_core` |
| `stitch_render` | Tiled compositing, annotation rendering (tiny-skia), previews | `stitch_core`, `stitch_formats`, `tiny-skia` |
| `stitch_bridge` | JSON bridge for Flutter FFI | `stitch_core`, `stitch_formats`, `stitch_render` |
| `stitch_cli` | CLI with clap | all above |

`stitch_cli` has all command logic in `src/main.rs` — no `commands/` module exists.

## Project format

```
projects/{id}/
├── project.json           # Serde, authoritative. Atomically written (tmp → rename).
├── project.json.recovery  # Auto-copied on every save.
├── sources/               # Content-hash-named copies of originals
├── thumbnails/
├── analysis/
│   ├── descriptors/
│   ├── masks/
│   └── joins.json
├── previews/
└── exports/
```

- `project.json` is the portable format — readable by both Dart and Rust.
- Drift/SQLite is only for the app index (recent projects, settings, watched folders), never project data.
- Image content is sha256-hashed; source filenames are `sha256:{hex[:16]}.{ext}`.

## Serialization conventions

- All JSON uses `camelCase` via `#[serde(rename_all = "camelCase")]`.
- Rust types in `stitch_core::types` are the single source of truth for the project schema.
- `AnnotationStyle` and `AnnotationGeometry` have manual `PartialEq`/`Eq` impls because they contain `f64` fields (Rust doesn't auto-derive those for floats). If you add new float fields, update these impls.

## Testing

- Rust: `cargo test --workspace` (130 tests across the workspace).
- The FFT-based `phase_correlation` is slow on first run (planner initialization) — tests use small images (32×32 to 128×256). Don't panic on timeouts.
- NCC tests must use non-uniform images; constant-value images have zero variance (division by zero).
- Flutter: generated bridge sources and the lockfile are committed; CI runs `flutter analyze`, `flutter test`, and platform builds. Use the repository-pinned SDK/tooling locally when available.
- Fixtures are deterministic synthetic image sequences; committed into `fixtures/` by category.

## Dependencies

- `notify` uses its cross-platform default backend set; Linux, Windows, and macOS support are selected by the crate for each target.
- `opencv` is intentionally absent. The pure-Rust alignment pipeline is validated directly.
- `image` crate is pinned to `features = ["png", "jpeg"]` — default codecs (gif, tiff, avif, etc.) are not enabled.

## Gotchas

- `stitch_render::annotations` uses `tiny-skia` for vector rendering. `tiny-skia` works with premultiplied alpha — pixel data is converted back/forth from `image::RgbaImage`.
- `TiledCanvas` uses a bounded LRU source cache while rendering stripes; preserve its memory-budget accounting when changing decode paths.
- PDF export is streamed via `stitch_formats::multipage_pdf_stream`. The zlib writer produces uncompressed DEFLATE store blocks — viewers may recompress.
- `AlignmentStatus` has an `is_rejected()` method on `stitch_core::types`. Use it instead of writing a match on the four rejected variants.
- `stitch_bridge::operation` runs long engine work on dedicated threads with cancellation tokens and a 256-entry event deque polled from Flutter. Progress reporting and cancellation flow through this module.
- The `floating_detection` module (`stitch_core::floating`) drives floating-control classification and reconstruction. `classify_tiles` produces masks, `expand_masks_edge_aware` grows them, `reconstruct_obscured_regions` substitutes unobstructed pixels. `FloatingMaskPolicy` applies `FloatingControlMode` at render time — detected masks stay `FloatingControl` in stored projects (never rewritten to `Keep`), so mode switches take effect without reanalysis.

## Repository layout

```
Cargo.toml          # workspace root (Rust)
crates/             # 5 Rust crates
apps/stitcher/      # Flutter application
packages/           # Flutter packages (domain, platform_api, adapters)
fixtures/           # deterministic fixture suite
.github/workflows/  # CI: checks, android, linux, windows
PLAN.md             # Full product spec
```
