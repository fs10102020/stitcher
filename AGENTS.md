# Cross-Platform Stitch Agent Notes

## Principles

- Do not preserve backward compatibility. Remove obsolete paths instead of adding compatibility layers, fallbacks, or migrations.
- Choose the simplest implementation that fully meets the current requirements. Avoid speculative abstractions, configuration, and indirection.
- Grow the system in layers. Start from the smallest version that works end to end, and add each new capability on top of a product that already works. Never trade a working product for unfinished complexity.
- Keep components modular and concerns clearly separated.
- Prefer established, well-maintained libraries when they reduce overall complexity or improve reliability. Do not reimplement common functionality without a clear reason.
- Lean on the dependencies already in the project before writing your own implementation or adding packages. Do not assume a library lacks a capability without checking its documentation and types.
- Make architectural decisions for the long term. Do not accept a stopgap that only works for now and is meant to be replaced later.

## Boundaries

- Flutter owns product UI and bounded previews. Rust owns decoding, alignment, project documents, full-resolution rendering, annotations, and export; full-resolution buffers never cross FRB.
- `stitch_core` must not know about Flutter, Android, dialogs, or shell objects. Only `stitch_bridge` may depend on `flutter_rust_bridge`.
- Rust may persist `originalReference` as opaque metadata, but must never dereference Android content URIs. Platform adapters resolve MediaStore, SAF, XDG, file-picker, and drag/drop behavior.
- Feature code consumes `PlatformServiceBundle` capabilities. Keep platform checks in `apps/stitcher/lib/main.dart` and implementations in `packages/stitcher_android` or `packages/stitcher_desktop`; do not add `Platform.isAndroid` branches to features.
- Project path resolution (`stitch_engine_gateway.dart:_resolveProjectPath`) always calls `ProjectStorageService.projectDirectoryForId` for the authoritative path. The disposable Drift index must never route Rust outside managed storage. Bootstrap garbage-collects indexed rows whose path does not match any managed directory.
- Flutter reaches Rust only through `apps/stitcher/lib/bridge/stitch_engine_gateway.dart`. Generated FRB sources are committed; do not call generated APIs directly from features.
- Rust crate ownership: `stitch_core` algorithms/schema, `stitch_formats` codecs/PDF, `stitch_render` composition/previews, `stitch_bridge` FRB, `stitch_cli` CLI. CLI command logic is in `crates/stitch_cli/src/main.rs`, not a `commands/` tree.

## Project Data

- `project.json` is the authoritative portable document. `project.json.recovery` is the previous valid save; writes are atomic. Drift stores only the disposable recent-project/settings/watched-folder/export-presets index.
- Rust types in `stitch_core::types` are the schema source of truth. Project JSON is `camelCase`. The loader accepts exactly `PROJECT_SCHEMA_VERSION`; schema changes bump that constant, require all persisted fields (no serde defaults), deny unknown fields, and add rejection/non-mutation tests for old, future, and malformed documents. Migrations are forbidden.
- Managed sources apply EXIF orientation before storage and hash normalized RGBA pixels together with image dimensions, not original file bytes. Color normalization (embedded ICC via tintbox, PNG gAMA, JPEG APP2, PQ/HLG cICP tone mapping to sRGB) happens inside the shared decode path, so hashes always describe working-space pixels; stored lossless copies re-decode through the identity fast path. Rendering blends in linear light. Desktop video staging preserves PQ/HLG transfers as 16-bit PNGs with BT.2020 metadata; Android's MediaRetriever already SDR-normalizes. Managed copies are always stored as lossless PNG so re-decoding produces pixels matching the hash. Android projects always use managed copies.
- `ExportSettings.format` is the single quality source: `ExportFormat::Jpeg(u8)` carries the JPEG quality, and `flatten_annotations` is a persisted field. There is no separate quality setting to keep in sync.
- `AnnotationStyle` and `AnnotationGeometry` contain floats and have manual `PartialEq`/`Eq`; update those implementations when adding fields. `AnnotationStyle.blurRadius`/`pixelateBlockSize` drive blur/pixelate halo effects; `SolidRedaction` is always fully opaque regardless of style opacity; the annotation editor disables the opacity slider for that tool.
- Text annotations shape per-run across a bundled font chain (Noto Sans + Noto Sans CJK JP/SC/TC/KR/HK from `assets/fonts/NotoSansCJK-Regular.ttc`); emoji/color fonts and full bidi are out of scope.
- Scaled exports render Lanczos-support padding around each stripe so output matches a whole-canvas resize at stripe boundaries; borders are painted in output space after resampling.
- Export presets persist through the Drift index (`ExportPresets` table, schema v4); the expanded composer layout shows the same Seams/Annotate/Crop/Export toolbar as compact.
- Linux file dialogs detect `org.freedesktop.portal.FileChooser` per operation and fall back to the classic GTK picker; Windows screenshot folders resolve through `SHGetKnownFolderPath` (dart:ffi) with the registry as fallback. Folder-watch events coalesce per path within 300 ms and inotify watch-limit exhaustion surfaces as `watchInotifyLimit`.
- `VideoImportService.pickVideo` obeys a byte quota, a cooperative `VideoImportCancellationToken`, and an `onProgress` callback; staging aborts with `video_staging_quota_exceeded`/`video_import_cancelled`.
- Use `AlignmentStatus::is_rejected()` in Rust and `JoinDescriptor.isRejected` in Dart. `JoinDescriptor.seamOrigin` distinguishes automatic from any manually edited seam state.
- The Dart seam surface is `StitchEngineGateway.updateSeam(SeamAdjustment)` (with `manualOverride` for rejected joins) and `requestSelectedSeamPreview`; the gateway maps them onto the Rust bridge's `update_seam_confirmed`/`request_selected_seam_preview`. Viewport-based preview APIs are gone.

## Tooling

- CI uses Flutter `3.44.7`; FRB is pinned to `2.12.0`. Repository-local tools, when provisioned, are `.tooling/flutter-sdk/flutter/bin/flutter` and `.tooling/frb-codegen/bin/flutter_rust_bridge_codegen`; `.tooling` is ignored and is not guaranteed in a clean checkout. Without it, install `cargo-expand 1.0.124` and `flutter_rust_bridge_codegen 2.12.0` with `cargo install <crate> --version <version> --locked`.
- Put the local Flutter SDK on `PATH` before Flutter or FRB commands: `export PATH="$PWD/.tooling/flutter-sdk/flutter/bin:$PATH"` from the repository root.
- Android builds use SDK platform/build-tools `36.0.0`, NDK `28.2.13676358`, and JDK 17+. Provisioned local paths are `.tooling/android-sdk` and `.tooling/jdk21/usr/lib/jvm/java-21-openjdk`; set `ANDROID_HOME`, `ANDROID_SDK_ROOT`, and `JAVA_HOME` explicitly.
- Bound every Cargo build/test phase: `CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2`; Rust tests also use `--test-threads=2`.
- This environment's Cargo registry is cache-only. After adding a crate, update `Cargo.lock` from the cache with a plain `cargo build --offline` (which updates the lock) before the `--locked` gates pass; CI resolves `--locked` normally.
- After build/test phases, inspect `pgrep -af 'cargo|rustc|flutter|dart|gradle|chromium|ffmpeg'` and terminate leaked repo-owned jobs. Do not kill the user's unrelated Chromium session.
- **Do not upgrade AGP or Gradle.** The app requires AGP `8.11.1` with Gradle `8.14.3` because three Cargokit copies (local `rust_builder`, `irondash_engine_context 0.5.5`, `super_native_extensions 0.9.1`) call Gradle's removed `Project.exec`. Flutter's own plugin compiles against AGP `8.11.1`. The `gradlew`, `gradlew.bat`, and `gradle-wrapper.jar` are committed so release CI works from a clean checkout. Also keep `android.newDsl=false` and `android.builtInKotlin=false` in `gradle.properties` while on Flutter 3.44.

## Verification

Run from the repository root:

```bash
cargo fmt --all -- --check
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo clippy --workspace --all-targets --all-features --locked -- -D warnings
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo build --workspace --all-targets --all-features --locked
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo test --workspace --all-features --locked -- --test-threads=2
CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo run --locked --bin stitch-cli -- --help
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
flutter test ../../packages/stitcher_widgets/test
flutter build linux --debug
xvfb-run -a flutter test integration_test/app_journey_test.dart -d linux
```

- Android host tests run from `apps/stitcher/android/`: `./gradlew :app:testDebugUnitTest --no-daemon --stacktrace` and `./gradlew :app:lintDebug --no-daemon --stacktrace` (lint is a CI gate).
- Authoritative Android evidence runs two host-driven targets against the pinned API 34 x86_64 emulator: `flutter drive --driver=test_driver/android_permission_denial_driver.dart --target=integration_test/android_product_journey_test.dart -d emulator-5554 --no-enable-impeller --dart-define=STITCHER_ANDROID_FULL_JOURNEY=true`, followed after app/media reset by the same command with `test_driver/android_journey_driver.dart`. See `.github/workflows/checks.yml` for exact setup and cleanup. `android_smoke_test.dart` is only the independent initialization diagnostic.
- Fixture correctness is checked with `CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo run --locked --bin stitch-cli -- benchmark fixtures/ --json`. The manual `benchmark.yml` workflow compares timing advisory-only at tolerance `0.50`; timing is not a PR/release gate. `--cancel-probe` additionally renders the largest fixture with mid-render cancellation and reports unwind latency, peak RSS, and per-category RSS high-water deltas.
- Release tags must be annotated and signed `v<version>` tags signed by a GitHub user on the `packaging/signing-keys/RELEASE_SIGNERS` allowlist. One `release.yml` runs `verify` (tag + versions + distribution), then Android/Linux/Windows builds in parallel, then `publish` (needs all three, draft-first idempotent). Publication also requires a successful `Quality gates` run for the exact tag SHA. Metadata checks are `python3 packaging/verify_release_version.py <version>` then `python3 packaging/validate_distribution.py <version>`; every commit runs `verify_release_version.py --self-consistent`. All third-party actions are pinned by commit SHA (validated by `validate_distribution.py`). Android release signing pins the expected cert digest (`ANDROID_RELEASE_CERT_SHA256`) and Windows pins the signing-cert thumbprint (`WINDOWS_SIGNING_CERT_THUMBPRINT`). `release.yml` also accepts `workflow_dispatch` with `dry_run=true` (default): it builds every platform with unsigned/self-signed packages, stages and uploads the artifacts, and reverifies them without publishing; only the `publish` job gets `contents: write`.

## Generated Files

- FRB inputs are `crate::api`, `crate::operation`, and `crate::watch` per `flutter_rust_bridge.yaml`. After any exported function, type, enum, field, or signature change, run from root:

```bash
export PATH="$PWD/.tooling/flutter-sdk/flutter/bin:$PATH"
.tooling/frb-codegen/bin/flutter_rust_bridge_codegen generate
```

- After ARB changes, run `flutter gen-l10n` from `apps/stitcher/`; generated localization Dart files are committed.
- After Drift schema/query changes, run `dart run build_runner build` from `apps/stitcher/`; `app_index_database.g.dart` is committed. Current `build_runner` has removed and ignores `--delete-conflicting-outputs`. The index is disposable: there is no Drift migration; an older schema fails open and the bootstrap quarantine/rebuild path recreates it.
- After dependency changes, run `flutter pub get`, then `flutter pub get --enforce-lockfile`; commit `apps/stitcher/pubspec.lock`. Package-level lockfiles are not authoritative.
- Color-management references under `fixtures/color-reference/` (lcms2 `transicc` ICC grid, FFmpeg/zimg PQ/HLG/primaries transfer data) are generated by `packaging/generate_color_reference.py`; regenerate after changing the color pipeline or the reference tools. Requires `ffmpeg` (zscale) and `transicc` (lcms2-utils).
- Never hand-edit generated FRB, localization, Drift, or plugin registrant output.

## Testing Traps

- Flutter widget tests use `FakeAsync`; real `dart:io` futures do not complete unless wrapped in `tester.runAsync(...)`. Keep filesystem-heavy adapter checks as ordinary tests where possible.
- Integration tests must wait for outgoing routes to disappear before touching widgets on the underlying route, and must scroll lazy lists before finding offscreen controls. `scrollUntilVisible` stops at cache-extent build (still off-screen): follow with `ensureVisible` before tapping. The seam editor's compact controls are a lazy ListView below the preview; widgets above the scroll position (including error banners) are disposed and cannot be found.
- Adapter tests are intentionally invoked from `apps/stitcher/` using `../../packages/.../test` so they use the committed app lockfile.
- FFT `phase_correlation` can be slow on first planner initialization. NCC fixtures must be non-uniform; constant images have zero variance.
- `image` enables only PNG and JPEG. Do not assume GIF, TIFF, AVIF, or other default codecs exist.
- All PNG streaming decoders (core region decode, tiled canvas, preview) require `EXPAND | ALPHA` and add `STRIP_16` only for SDR sources; files declaring a PQ/HLG `cICP` transfer decode at 16-bit (no `STRIP_16`) and are tone-mapped to sRGB. Omitting `EXPAND` corrupts indexed/palette PNGs.
- `UnavailableStitchEngineGateway.requestPreviewPath` throws synchronously (providers.dart); widget-test fakes that pump the composer or seam editor must override it (e.g. return `Future.error`) or the first build crashes.
- `flutter analyze` can report stale package-resolution errors (e.g. `package:dbus` or `package:desktop_drop` "URI doesn't exist") right after `flutter pub get`; kill lingering `analysis_server` processes (`pkill -f analysis_server`) and re-run before investigating.
- Golden captures live under `test/goldens/` (deterministic test font); regenerate with `flutter test test/golden_matrix_test.dart --update-goldens`. Responsive breakpoints live in `packages/stitcher_widgets` (`StitcherBreakpoints`: compact 600, expanded 1024); `test/responsive_matrix_test.dart` pins the layout branch per width (390/800/1280).
- Alignment preprocessing uses Rec.709 luminance. CLI grouping prefilter and seam computation intentionally use Rec.601; do not normalize them accidentally.

## Runtime Traps

- `stitch_bridge::operation` owns long-running worker threads, cancellation tokens, and the polled event queue. In Flutter, cancellable streams use `StreamSubscription.listen()` plus `Completer`, not `await for`, so disposal can cancel the subscription and trigger bridge cleanup.
- Operation stream consumers must observe exactly one `succeeded` terminal event before treating an operation as success. A stream that closes without a terminal event is a stable failure (`analysis_incomplete` / `reorder_analysis_incomplete`), not success.
- Export follows a commit-wins contract: Rust guarantees the output is durable when a `succeeded` terminal event is emitted. Flutter must not override this with a late cancellation request.
- FRB's `Uint64List` conflicts with `dart:typed_data`; import `flutter_rust_bridge_for_generated.dart` with `show Uint64List` for calls such as mask deletion.
- Annotation editor previews must pass `includeAnnotations: false`; Flutter paints live annotations over an annotation-free Rust preview.
- `SolidRedaction` is always fully opaque regardless of style opacity; the annotation editor disables the opacity slider for that tool.
- `tiny-skia` annotation pixels are premultiplied alpha. Convert explicitly when moving between it and `image::RgbaImage`.
- Smart vertical rendering errors with `joinRequiresReview` when any adjacent pair has no enabled stitch — it must never silently degrade to plain stacking.
- Annotations are stored in document pixels; the annotation editor and crop UI transform by `crop.x/crop.y` (`_toDocument`, `_AnnotationPainter.cropOffset`) and use the descriptor's `documentWidth/documentHeight` for full-canvas bounds.
- `TiledCanvas` has a bounded LRU source cache and streamed PDF/sliced export paths. Preserve memory-budget accounting and avoid whole-canvas buffers. PDF page spools are registered for cleanup before rendering; cancellation or mid-page errors never leak spool files. Annotation overlay assets share the same byte-accounted cache.
- JPEG exports are spooled and only limited by the 65 535-pixel axis cap (`jpegDimensionLimit`), never by whole-canvas budget; preflight dimensions before rendering.
- Desktop sliced export selects an existing parent but gives Rust a non-existing child directory. Android renders only to app cache, then the adapter publishes validated slices through SAF; tree URIs never enter Rust and publication is not resumed after process death.
- Original deletion is offered only after durable export. Eligibility belongs to `DeleteOriginalAssetsService.canDeleteReference`; Android accepts item-level MediaStore URIs and returns whether system consent was approved.
- When copying `JoinDescriptor` or `ProjectDescriptor`, preserve every field — especially `seamOrigin` (which defaults to `'auto'` if omitted) and saved export settings (`savedExportFormat`, `savedExportQuality`, etc.).
- `AppIndexRepository.writeSetting` validates values are scalar (null, bool, num, String). Do not persist lists or maps in the Drift settings table.
- Shared index quarantine/project enumeration/MIME helpers live in `package:stitcher_platform_api/platform_storage_helpers.dart`. Only `stitcher_desktop` imports `desktop_drop`; features receive paths through `FileDropTargetService`.
- Android export destination services (`ExportDestinationService`, `SlicedExportDestinationService`, `requiresExportFinalization`) are installed only after the native host confirms `canSaveToMediaStore == true`. `_saveToMediaStore` requires a non-empty `uri` in the native response.
