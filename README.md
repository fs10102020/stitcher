# Cross-Platform Stitch

Cross-Platform Stitch is an offline Android, Windows, and Linux app for turning overlapping screenshots into one editable document. Flutter owns the product UI, while a shared pure-Rust engine owns full-resolution decoding, alignment, seam selection, compositing, annotations, project recovery, and PNG/JPEG/PDF export. The same engine is available through the first-class `stitch-cli` command.

The app has no account, advertising, analytics, telemetry, or cloud image processing. See [PRIVACY.md](PRIVACY.md) for the complete privacy contract.

Maintainers should start with [CONTRIBUTING.md](CONTRIBUTING.md), [RELEASING.md](RELEASING.md), and [SECURITY.md](SECURITY.md). Current changes are tracked in [CHANGELOG.md](CHANGELOG.md); the checked-in `0.1.0` version is metadata, not evidence that a signed release tag exists.

## Repository layout

- `crates/` — the five Rust engine, format, renderer, bridge, and CLI crates.
- `apps/stitcher/` — the adaptive Flutter application and native shells.
- `packages/` — platform-neutral domain APIs plus Android and desktop adapters.
- `fixtures/` — deterministic screenshot sequences used by engine tests.
- `packaging/` — Flatpak, AppImage, AUR, Windows installer, and F-Droid recipes.
- `PLAN.md` — the product and architecture specification.

Full-resolution image buffers never cross the Dart/Rust boundary. Flutter receives only bounded preview paths and portable metadata. The supported image codecs are deliberately limited to PNG and JPEG.

Screen-recording import uses platform media decoders to stage timestamped PNG
frames, then the shared Rust engine removes duplicates, detects pauses and
direction changes, and selects stitchable keyframes. Android's system decoder
provides normalized frames. Desktop preserves SDR or PQ/HLG transfer metadata
while staging so Rust can tone-map into its sRGB working space. Desktop builds
discover user-installed `ffmpeg` and `ffprobe` beside the application or on
`PATH` (or through `STITCHER_FFMPEG` / `STITCHER_FFPROBE`); FFmpeg is not
bundled, and the video control is hidden when those optional tools are
unavailable.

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
flutter test ../../packages/stitcher_platform_api/test
flutter test ../../packages/stitcher_widgets/test
flutter build linux --debug         # Windows and Android builds run on their supported hosts
```

Android host tests run from `apps/stitcher/android` with
`./gradlew :app:testDebugUnitTest` and `./gradlew :app:lintDebug`. Linux runs a
real-engine three-source editing/reopen journey and separate PNG, JPEG, PDF, and
sliced-PNG artifact journeys. Android runs API 34 host-driven permission-denial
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
stitch-cli group screenshots/
stitch-cli stitch screenshots/ --output result.png
stitch-cli project create screenshots/*.png --output my-project
stitch-cli render my-project --output result.pdf
```

Run `stitch-cli --help` for the complete command set.

## License

Cross-Platform Stitch is available under the [MIT License](LICENSE).
