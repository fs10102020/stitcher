# Cross-Platform Stitch

Cross-Platform Stitch is an offline Android, Windows, Linux, and iOS-intake app for turning overlapping screenshots into one editable document. Flutter owns the product UI, while a shared pure-Rust engine owns full-resolution decoding, alignment, seam selection, compositing, annotations, Telea+Criminisi inpainting, procedural studio device mockups, project recovery, and PNG/JPEG/lossless-WebP/PDF/sliced-PNG export. The same engine is available through the first-class `stitch-cli` command.

Core stitching, editing, and export are offline with no account, advertising, analytics, telemetry, or mandatory cloud image processing; optional desktop Tools capabilities (Chromium CDP / Firefox WebDriver BiDi web capture, local `tesseract` OCR, opt-in HTTPS cloud sync, and permission-reviewed plugin downloads) are disabled unless explicitly invoked or configured. See [PRIVACY.md](PRIVACY.md) for the complete privacy contract.

Maintainers should start with [CONTRIBUTING.md](CONTRIBUTING.md), [RELEASING.md](RELEASING.md), and [SECURITY.md](SECURITY.md). Current changes are tracked in [CHANGELOG.md](CHANGELOG.md); the checked-in `0.1.0` version is metadata, not evidence that a signed release tag exists.

## Repository layout

- `crates/` — the five Rust engine, format, renderer, bridge, and CLI crates.
- `apps/stitcher/` — the adaptive Flutter application and native shells.
- `packages/` — platform-neutral domain and service contracts (`stitcher_domain`, `stitcher_platform_api`), shared UI primitives (`stitcher_widgets`), plus Android, desktop, and iOS adapters (`stitcher_android`, `stitcher_desktop`, `stitcher_ios`).
- `fixtures/` — deterministic screenshot sequences used by engine tests.
- `fixtures/annotations/` — the shared all-types annotation document, crop and
  region contract used by Rust reference renders and Flutter editor goldens.
- `fixtures/video/` — deterministic SDR/PQ/HLG recording fixtures and probes.
- `packaging/` — Flatpak, AppImage, AUR, Windows installer, and F-Droid recipes.
- `packaging/capability_matrix.json` — typed platform availability and evidence states for expanded capabilities.
- `PLAN.md` — the product and architecture specification.

Full-resolution image buffers never cross the Dart/Rust boundary. Flutter receives only bounded preview paths and portable metadata. PNG, JPEG, and WebP (including EXIF orientation and ICC profiles) are decoded and normalized by the shared Rust path, which exports PNG, JPEG, lossless WebP, PDF, and sliced PNG. AVIF is content-probed via bounded ISO-BMFF `ispe`/`pitm`/`irot` parsing with a deterministic fixture and reports a typed native-decoder-unavailable error; HEIF/HEIC follows the same explicit unavailable boundary rather than being relabeled as JPEG. Android and iOS adapters transcode AVIF/HEIF through device-native decoders when the platform provides them.

Screen-recording import uses platform media decoders to stage timestamped PNG
frames, then the shared Rust engine removes duplicates, detects pauses and
direction changes, and selects stitchable keyframes. Android's system decoder
provides normalized frames. Desktop preserves SDR or PQ/HLG transfer metadata
while staging so Rust can tone-map into its sRGB working space. Desktop builds
discover user-installed `ffmpeg` and `ffprobe` beside the application or on
`PATH` (or through `STITCHER_FFMPEG` / `STITCHER_FFPROBE`); FFmpeg is not
bundled, and the video control is hidden when those optional tools are
unavailable. The checked-in manifest and probes make the desktop timestamp,
selection, cleanup, and HDR working-space contracts reproducible; Android
uses its native decoder and reports typed limitations when a system image
cannot decode PQ/HLG.

## Build and test

The repository pins generated bridge sources and the Flutter lockfile. With Rust and the repository-compatible Flutter SDK installed, the bounded local gates are:

```bash
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo fmt --all -- --check
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo clippy --workspace --all-targets --all-features --locked -- -D warnings
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo test --workspace --all-features --locked -- --test-threads=2
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo run --locked --bin stitch-cli -- --help

cd apps/stitcher
flutter pub get --enforce-lockfile
flutter analyze --fatal-infos --fatal-warnings
flutter test
flutter test ../../packages/stitcher_android/test
flutter test ../../packages/stitcher_desktop/test
flutter test ../../packages/stitcher_ios/test
flutter test ../../packages/stitcher_platform_api/test
flutter test ../../packages/stitcher_widgets/test
flutter build linux --debug         # Windows, Android, and iOS builds run on their supported hosts
```

Targeted coverage is a separate, sequential gate because generated bindings
and platform-specific code should not distort product thresholds. The exact
LCOV paths, minimums, generated-file exclusions, and stable-Rust line-only
rule are checked by
[`packaging/validate_coverage.py`](packaging/validate_coverage.py) against
[`packaging/coverage_contract.json`](packaging/coverage_contract.json).
Run the coverage commands in [CONTRIBUTING.md](CONTRIBUTING.md) when changing
project validation, cancellation, rendering budgets, release validators, or
platform adapters.

Android host tests run from `apps/stitcher/android` with
`./run_host_gate.sh test`, `./run_host_gate.sh lint`, or `./run_host_gate.sh both`. Linux runs a
real-engine three-source editing/reopen journey, separate PNG, JPEG, lossless WebP, PDF,
sliced-PNG, and procedural device-mockup artifact journeys, and an SDR/PQ/HLG recording journey. Android runs API 34 host-driven permission-denial
and full MediaStore/project/export/reopen/share-intent journeys; the smaller
initialization smoke remains an independent diagnostic. Windows CI schedules
the same desktop real-engine journeys, but hosted results are not claimed until
a successful run is recorded in
[RELEASE_EVIDENCE.md](RELEASE_EVIDENCE.md). Production releases accept
annotated, GitHub-verified signed `v*` tags and validate that the tag, Cargo
workspace, Flutter package, installer, and store metadata versions agree. A
separate manual dry-run builds all platform packages without publishing;
Android artifacts are unsigned and Windows artifacts use an ephemeral test
certificate. See [CONTRIBUTING.md](CONTRIBUTING.md) for exact commands and CI
details.

## CLI examples

```bash
stitch-cli inspect shot-01.png shot-02.png
stitch-cli group screenshots/ --json
stitch-cli stitch screenshots/ --output result.webp --format webp --auto-order
stitch-cli project create screenshots/*.png --output my-project
stitch-cli project analyze my-project --json
stitch-cli render my-project --output result.webp --format webp
stitch-cli mockup --input my-project --preset desktop-laptop --output framed.png
stitch-cli video frames/ --json
```

Run `stitch-cli --help` for the complete command set.

## License

Cross-Platform Stitch is available under the [MIT License](LICENSE).
