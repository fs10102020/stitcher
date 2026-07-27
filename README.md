# Cross-Platform Stitch

Cross-Platform Stitch is an offline Android, Windows, and Linux app for turning overlapping screenshots into one editable document. Flutter owns the product UI, while a shared pure-Rust engine owns full-resolution decoding, alignment, seam selection, compositing, annotations, project recovery, and PNG/JPEG/PDF export. The same engine is available through the first-class `stitch-cli` command.

The app has no account, advertising, analytics, telemetry, or cloud image processing. See [PRIVACY.md](PRIVACY.md) for the complete privacy contract.

## Repository layout

- `crates/` — the five Rust engine, format, renderer, bridge, and CLI crates.
- `apps/stitcher/` — the adaptive Flutter application and native shells.
- `packages/` — platform-neutral domain APIs plus Android and desktop adapters.
- `fixtures/` — deterministic screenshot sequences used by engine tests.
- `packaging/` — Flatpak, AppImage, AUR, Windows installer, and F-Droid recipes.
- `PLAN.md` — the product and architecture specification.

Full-resolution image buffers never cross the Dart/Rust boundary. Flutter receives only bounded preview paths and portable metadata. The supported image codecs are deliberately limited to PNG and JPEG.

Screen-recording import uses platform media decoders to stage timestamped SDR PNG frames, then the shared Rust engine removes duplicates, detects pauses and direction changes, and selects stitchable keyframes. Android uses its system media decoder. Desktop builds discover `ffmpeg` and `ffprobe` beside the application or on `PATH` (or through `STITCHER_FFMPEG` / `STITCHER_FFPROBE`); the video control is hidden when those optional tools are unavailable.

## Build and test

The repository pins generated bridge sources and the Flutter lockfile. With Rust and the repository-compatible Flutter SDK installed:

```bash
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --all-features --locked -- -D warnings
cargo test --workspace --all-features --locked
cargo run --locked --bin stitch-cli -- --help

cd apps/stitcher
flutter pub get --enforce-lockfile
flutter analyze --fatal-infos --fatal-warnings
flutter test
flutter build linux --release       # or windows / apk / appbundle
```

Android host tests run from `apps/stitcher/android` with `./gradlew :app:testDebugUnitTest`. Release workflows accept signed `v*` tags only and validate that the tag, Cargo workspace, Flutter package, installer, and store metadata versions agree.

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
