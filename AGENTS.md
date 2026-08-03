# Cross-Platform Stitch Agent Notes

## Boundaries

- Flutter owns product UI and bounded previews. Rust owns decoding, alignment, project documents, full-resolution rendering, annotations, and export; full-resolution buffers never cross FRB.
- `stitch_core` must not know about Flutter, Android, dialogs, or shell objects. Only `stitch_bridge` may depend on `flutter_rust_bridge`.
- Rust may persist `originalReference` as opaque metadata, but must never dereference Android content URIs. Platform adapters resolve MediaStore, SAF, XDG, file-picker, and drag/drop behavior.
- Feature code consumes `PlatformServiceBundle` capabilities. Keep platform checks in `apps/stitcher/lib/main.dart` and implementations in `packages/stitcher_android` or `packages/stitcher_desktop`; do not add `Platform.isAndroid` branches to features.
- Project path resolution (`stitch_engine_gateway.dart:_resolveProjectPath`) always calls `ProjectStorageService.projectDirectoryForId` for the authoritative path. The disposable Drift index must never route Rust outside managed storage. Bootstrap garbage-collects indexed rows whose path does not match any managed directory.
- Flutter reaches Rust only through `apps/stitcher/lib/bridge/stitch_engine_gateway.dart`. Generated FRB sources are committed; do not call generated APIs directly from features.
- Rust crate ownership: `stitch_core` algorithms/schema, `stitch_formats` codecs/PDF, `stitch_render` composition/previews, `stitch_bridge` FRB, `stitch_cli` CLI. CLI command logic is in `crates/stitch_cli/src/main.rs`, not a `commands/` tree.

## Project Data

- `project.json` is the authoritative portable document. `project.json.recovery` is the previous valid save; writes are atomic. Drift stores only the disposable recent-project/settings/watched-folder index.
- Rust types in `stitch_core::types` are the schema source of truth. Project JSON is `camelCase` and schema changes require migration/round-trip tests.
- Managed sources apply EXIF orientation before storage and hash normalized RGBA pixels together with image dimensions, not original file bytes. Managed copies are always stored as lossless PNG so re-decoding produces pixels matching the hash. Android projects always use managed copies.
- `AnnotationStyle` and `AnnotationGeometry` contain floats and have manual `PartialEq`/`Eq`; update those implementations when adding fields.
- Use `AlignmentStatus::is_rejected()` in Rust and `JoinDescriptor.isRejected` in Dart. `JoinDescriptor.seamOrigin` distinguishes automatic from any manually edited seam state.

## Tooling

- CI uses Flutter `3.44.7`; FRB is pinned to `2.12.0`. Repository-local tools, when provisioned, are `.tooling/flutter-sdk/flutter/bin/flutter` and `.tooling/frb-codegen/bin/flutter_rust_bridge_codegen`; `.tooling` is ignored and is not guaranteed in a clean checkout.
- Put the local Flutter SDK on `PATH` before Flutter or FRB commands: `export PATH="$PWD/.tooling/flutter-sdk/flutter/bin:$PATH"` from the repository root.
- Bound every Cargo build/test phase: `CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2`; Rust tests also use `--test-threads=2`.
- After build/test phases, inspect `pgrep -af 'cargo|rustc|flutter|dart|gradle|chromium|ffmpeg'` and terminate leaked repo-owned jobs. Do not kill the user's unrelated Chromium session.
- **Do not upgrade AGP or Gradle.** The app requires AGP `8.11.1` with Gradle `8.14.3` because three Cargokit copies (local `rust_builder`, `irondash_engine_context 0.5.5`, `super_native_extensions 0.9.1`) call Gradle's removed `Project.exec`. Flutter's own plugin compiles against AGP `8.11.1`. The `gradlew`, `gradlew.bat`, and `gradle-wrapper.jar` are committed so release CI works from a clean checkout. Also keep `android.newDsl=false` and `android.builtInKotlin=false` in `gradle.properties` while on Flutter 3.44.

## Verification

Run from the repository root:

```bash
cargo fmt --all -- --check
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo clippy --workspace --all-targets --all-features --locked -- -D warnings
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo build --workspace --all-targets --all-features --locked
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo test --workspace --all-features --locked -- --test-threads=2
cargo run --locked --bin stitch-cli -- --help
```

Focused Rust test:

```bash
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo test -p stitch_core <test_filter> -- --test-threads=2
```

Run Flutter commands from `apps/stitcher/`:

```bash
flutter pub get --enforce-lockfile
flutter analyze --fatal-infos --fatal-warnings
flutter test
flutter test test/export_controller_test.dart --plain-name '<test name>'
flutter test ../../packages/stitcher_android/test
flutter test ../../packages/stitcher_desktop/test
flutter test ../../packages/stitcher_platform_api/test
flutter build linux --debug
xvfb-run -a flutter test integration_test/app_journey_test.dart -d linux
```

- Android host tests run from `apps/stitcher/android/`: `./gradlew :app:testDebugUnitTest --no-daemon --stacktrace`.
- Android real-engine smoke tests run against the pinned API 34 x86_64 emulator: `flutter test integration_test/android_smoke_test.dart -d emulator-5554` from `apps/stitcher/`.
- Fixture behavior is checked with `cargo run --locked --bin stitch-cli -- benchmark fixtures/`. CI also compares `fixtures/baseline.json` with tolerance `0.15`; this includes wall-clock timings and can be noisy locally.
- Release metadata checks are `python3 packaging/verify_release_version.py <version>` then `python3 packaging/validate_distribution.py <version>`.

## Generated Files

- FRB inputs are `crate::api`, `crate::operation`, and `crate::watch` per `flutter_rust_bridge.yaml`. After any exported function, type, enum, field, or signature change, run from root:

```bash
export PATH="$PWD/.tooling/flutter-sdk/flutter/bin:$PATH"
.tooling/frb-codegen/bin/flutter_rust_bridge_codegen generate
```

- After ARB changes, run `flutter gen-l10n` from `apps/stitcher/`; generated localization Dart files are committed.
- After Drift schema/query changes, run `dart run build_runner build --delete-conflicting-outputs` from `apps/stitcher/`; `app_index_database.g.dart` is committed.
- After dependency changes, run `flutter pub get`, then `flutter pub get --enforce-lockfile`; commit `apps/stitcher/pubspec.lock`. Package-level lockfiles are not authoritative.
- Never hand-edit generated FRB, localization, Drift, or plugin registrant output.

## Testing Traps

- Flutter widget tests use `FakeAsync`; real `dart:io` futures do not complete unless wrapped in `tester.runAsync(...)`. Keep filesystem-heavy adapter checks as ordinary tests where possible.
- Integration tests must wait for outgoing routes to disappear before touching widgets on the underlying route, and must scroll lazy lists before finding offscreen controls.
- Adapter tests are intentionally invoked from `apps/stitcher/` using `../../packages/.../test` so they use the committed app lockfile.
- FFT `phase_correlation` can be slow on first planner initialization. NCC fixtures must be non-uniform; constant images have zero variance.
- `image` enables only PNG and JPEG. Do not assume GIF, TIFF, AVIF, or other default codecs exist.
- All PNG streaming decoders (core region decode, tiled canvas, preview) require `EXPAND | ALPHA | STRIP_16`; omitting `EXPAND` corrupts indexed/palette PNGs.
- Alignment preprocessing uses Rec.709 luminance. CLI grouping prefilter and seam computation intentionally use Rec.601; do not normalize them accidentally.

## Runtime Traps

- `stitch_bridge::operation` owns long-running worker threads, cancellation tokens, and the polled event queue. In Flutter, cancellable streams use `StreamSubscription.listen()` plus `Completer`, not `await for`, so disposal can cancel the subscription and trigger bridge cleanup.
- Operation stream consumers must observe exactly one `succeeded` terminal event before treating an operation as success. A stream that closes without a terminal event is a stable failure (`analysis_incomplete` / `reorder_analysis_incomplete`), not success.
- Export follows a commit-wins contract: Rust guarantees the output is durable when a `succeeded` terminal event is emitted. Flutter must not override this with a late cancellation request.
- FRB's `Uint64List` conflicts with `dart:typed_data`; import `flutter_rust_bridge_for_generated.dart` with `show Uint64List` for calls such as mask deletion.
- Annotation editor previews must pass `includeAnnotations: false`; Flutter paints live annotations over an annotation-free Rust preview.
- `tiny-skia` annotation pixels are premultiplied alpha. Convert explicitly when moving between it and `image::RgbaImage`.
- `TiledCanvas` has a bounded LRU source cache and streamed PDF/sliced export paths. Preserve memory-budget accounting and avoid whole-canvas buffers. PDF page spools are registered for cleanup before rendering; cancellation or mid-page errors never leak spool files.
- Desktop sliced export selects an existing parent but gives Rust a non-existing child directory. Android renders only to app cache, then the adapter publishes validated slices through SAF; tree URIs never enter Rust and publication is not resumed after process death.
- Original deletion is offered only after durable export. Eligibility belongs to `DeleteOriginalAssetsService.canDeleteReference`; Android accepts item-level MediaStore URIs and returns whether system consent was approved.
- When copying `JoinDescriptor` or `ProjectDescriptor`, preserve every field — especially `seamOrigin` (which defaults to `'auto'` if omitted) and saved export settings (`savedExportFormat`, `savedExportQuality`, etc.).
- `AppIndexRepository.writeSetting` validates values are scalar (null, bool, num, String). Do not persist lists or maps in the Drift settings table.
- Shared index quarantine/project enumeration/MIME helpers live in `package:stitcher_platform_api/platform_storage_helpers.dart`. Only `stitcher_desktop` imports `desktop_drop`; features receive paths through `FileDropTargetService`.
- Android export destination services (`ExportDestinationService`, `SlicedExportDestinationService`, `requiresExportFinalization`) are installed only after the native host confirms `canSaveToMediaStore == true`. `_saveToMediaStore` requires a non-empty `uri` in the native response.
