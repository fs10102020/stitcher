# Changelog

Changes are listed by source version. A version in `Cargo.toml` or
`pubspec.yaml` is metadata only; a public release also requires the signed-tag
and artifact evidence described in [RELEASING.md](RELEASING.md).

## Unreleased

- Added maintainer instructions for pinned toolchains, generated sources,
  bounded gates, adapter/widget tests, integration evidence, release control,
  signing, rollback, and privacy review.
- Separated deterministic fixture correctness from advisory timing comparison.
- Added static fixture-manifest evidence and package/release validation to the
  quality workflow.
- Clarified current platform evidence, recording backend prerequisites,
  no-migration policy, expanded capability targets, and local retention
  behavior.
- Added a persisted Linux three-source editing journey covering seam correction,
  opaque redaction, crop, reorder, export, close, and reopen.
- Added independent real-engine PNG, JPEG, PDF, and sliced-PNG journeys with
  deterministic artifact validation.
- Added API 34 Android journeys for real photo-permission denial, MediaStore
  discovery/import/export, managed Rust project analysis, reopen, and genuine
  single/multiple share-intent intake with durable queue acknowledgement.
- Added a narrowly scoped, token-gated, read-only Android debug evidence seam;
  it is unavailable in non-debuggable builds.
- Added deterministic SDR, PQ, and HLG recording fixtures with manifest,
  timestamp, selection, direction-boundary, and HDR tone-map contracts.
- Added real desktop recording staging/selection evidence for quota,
  cancellation, malformed input, and cleanup, plus the API 34 Android native
  SDR staging journey with explicit typed HDR decoder limitations.
- Added the shared all-types annotation parity fixture with CJK text, crop
  offsets, managed image overlays, effect halos, opaque redaction, and
  representative 0.5x/1x/2x Rust region checks, plus compact/expanded/cropped
  Flutter editor goldens using the real managed overlay asset.
- Corrected Flutter annotation preview crop scaling, persisted rotation,
  shape alpha, arrowheads, bundled CJK fallback, bounded blur/pixelate
  previews, and z-order painting so overlapping annotations follow document
  order instead of being flattened into a final vector layer.
- Added sequential targeted LCOV gates for project/recovery validation,
  operation cancellation, render budgets, release validators, and Android,
  desktop, and platform adapters; generated FRB/Drift/localization records
  are excluded from thresholds and stable Rust uses explicit line thresholds
  plus branch-sensitive tests.
- Replaced single-run debug benchmark timing with an explicit optimized,
  warmed, serial fixture mode that reports median/p90/p95/MAD, process RSS
  high-water semantics, typed cancellation latency distributions, and an
  advisory one-sided schema-2 baseline comparison; the historical schema-1
  correctness baseline remains readable.
- Added a debug-only, token-gated Android memory evidence sampler for bounded
  PNG/JPEG/PDF/sliced exports and SDR/PQ/HLG recording staging. The host runner
  classifies physical devices with adb, caps sampling and never boots an
  emulator; the current local run records a typed `no_connected_device`
  receipt rather than claiming physical measurements.
- Capped the Android verification profile for the constrained development host
  at a 1.5 GiB emulator, Gradle `-Xmx2G`, one worker, and no Gradle daemon.
- Replaced email-based release signer matching with exact full PGP issuer
  fingerprints, added an explicit pending-enrollment block, and put the
  Android, Windows, and publication jobs behind named GitHub Environments.
- Added CODEOWNERS and a checked-in repository-security baseline for branch
  protection, workflow/signing review, protected environments, and private
  vulnerability reporting. GitHub-side settings remain explicitly open until
  their administrative evidence exists.
- Centralized final package trust checks: APK/AAB signer digests, exact Android
  identity/version/ABI/permissions, desktop commit/source-epoch/Flutter
  metadata, and bounded artifact-content scans for undeclared executables,
  symbols, key material, caches, and bundled FFmpeg.
- Added a deterministic CycloneDX SBOM and license policy covering the locked
  Cargo, Dart, Gradle, toolchain, and commit-pinned workflow inputs. License
  records with no SPDX metadata remain explicit `NOASSERTION` review items;
  generated evidence is path-free and byte-stable for the same commit, epoch,
  and toolchain.
- Added commit-bound release provenance that hashes every platform asset,
  checksum sidecar, and SBOM, plus a least-privilege GitHub provenance-
  attestation job. Local provenance stays blocked until a real release signer
  is enrolled; dry runs still generate and verify the complete local dossier.
- Added a committed Android Gradle dependency lock, exact pins for Flutter's
  dynamic integration-test AndroidX ranges, and a locked runner template for
  Cargokit. The real Cargokit wrapper now has an offline/no-install probe and
  refuses toolchain or SDK installation fallback when offline mode is active.
- Added the store acceptance ledger, stable privacy URL contract, reviewed
  `en-US` listing inventory, engineering screenshot candidates, 1024x500
  feature graphic, AppStream pedantic check, Flatpak ownership boundary,
  monotonic MSIX version mapping, and release-shaped AUR `.SRCINFO` generation
  and validation.
- Added the binding expanded-capability slice: a bounded OpenCV reference
  receipt, real WebP/AVIF fixtures with malformed and oversized rejection,
  explicit AVIF/HEIF decoder-unavailable errors, expanded platform MIME/file
  associations, and streamed cloud/plugin cancellation, size, digest,
  traversal, symlink, and temporary-file recovery tests.
- Replaced desktop full-page web capture's tall-viewport approximation with a
  bounded Chromium CDP scroll/stitch backend and loopback receipt; added the
  fake-service Tools journey for capture, web capture, OCR copy, mockups,
  cloud push, plugin approval/isolation, localized unavailable/error states,
  and disposal cleanup. Added the machine-checked cross-platform capability
  matrix and required HTTPS/bearer authentication for production cloud sync.
- Refreshed the responsive home-shell and annotation-editor goldens for the
  Tools destination and generative-removal fixture coverage; the serialized
  local handoff now includes the full 97-test app suite, package gates, the
  Linux debug build, and the real Linux integration journey.
- Removed F-Droid recipe bootstrap/network operations, added the typed
  network-restricted runner, and added shared package metadata links for the
  checksum manifest, SBOM, provenance, and privacy policy. Provider, native
  install, clean-environment, signing, and two-person review receipts remain
  explicit release gates.
- Hardened asynchronous Drift index recovery so failed repository-created
  executors close before quarantine, isolated the intentional multi-instance
  test warning, and added warning-free bootstrap/reopen coverage.
- Added a checked-in Android host-gate wrapper that validates Flutter/Dart,
  SDK, and JDK roots, keeps Cargokit offline, and bounds Gradle/Cargo work for
  constrained hosts. The wrapper's unit and lint gates both pass locally.
- Changed Linux bundle assembly to require a release-compatible CLI, strip
  release symbols, and use single-threaded xz `-6` compression so release
  packaging does not need the earlier high-memory `-9e` preset.
- Closed the constrained-host local verification phase with warning-free Drift
  recovery coverage, reproducible Android host gates, bounded Linux packaging,
  33 packaging tests, 9 fixture tests, 97 app tests, 65 of 66
  platform/desktop/iOS tests, and a passing Linux real-engine journey; the real
  Chromium CDP loopback capture test remains an open 15-second timeout (an
  earlier green claim was retracted).
- Added the hosted CI/repository administration audit to the release ledger:
  historical workflow failures were compared with the current worktree, while
  missing branch protection, environments, remote CODEOWNERS, hosted checks,
  Windows HTTPS timestamp enforcement, and possible historical signing-secret
  rotation remain explicit open gates.
- Hardened Windows installer/MSIX timestamping to require HTTPS, removed the
  workflow HTTP fallback, made the smoke workflow explicit, and added a
  regression test covering both signing scripts and both workflows.
- Reconciled repository hygiene and documentation: removed the unreferenced
  19.5 MiB duplicate `apps/stitcher/assets/fonts/NotoSansCJK-Regular.ttc` copy,
  fixed `packaging/run_opencv_reference.py` to enforce PNG pixel limits before
  checking optional `cv2` availability, updated `PRIVACY.md` and `RELEASING.md`
  to match current Phase 8/9 behavior, retracted the stale CDP pass claim in
  `RELEASE_EVIDENCE.md`, and recorded remaining Phase 8 implementation gaps in
  `PLAN.md` and `packaging/capability_matrix.json`.
- Completed all planned Phase 8 feature implementations and local verification:
  - Added Android `MediaProjectionForegroundService` (`foregroundServiceType="mediaProjection"`,
    non-exported) with strict `startForeground()`-before-`getMediaProjection()`
    readiness ordering, updated `AndroidManifest.xml`, `verify_android_package.py`,
    and `validate_distribution.py`, and added JVM unit tests (`AndroidScreenCaptureTest`).
  - Replaced Linux Wayland's broken `ffmpeg -f pipewire -i 0` capture with real
    `xdg-desktop-portal` ScreenCast D-Bus negotiation + PipeWire GStreamer
    (`gst-launch-1.0 -e pipewiresrc`) capture, and updated Windows FFmpeg live
    capture to finalize gracefully via `'q\n'` stdin (`gdigrab` / `ddagrab`).
  - Added real Rust device-mockup compositing (`stitch_render::mockup`), exposed
    `export_project_mockup` over regenerated FRB bindings and `stitch-cli mockup`,
    and upgraded Tools mockup cards into interactive mockup exports with
    `Cover top` / `Cover` / `Contain` fit-mode selection.
  - Added `LocalVideoStagingService` across desktop and Android and wired
    `AdvancedToolsScreen` live-capture video and web-capture PNG handoffs
    directly into `ManualImportScreen` with safe temporary-file ownership transfer.
  - Added runtime-configurable HTTPS + session-only bearer-token desktop Cloud
    Sync and Plugin Catalog services (`ConfigurableDesktopCloudSyncService`,
    `ConfigurableDesktopPluginCatalogService`) and Tools configuration dialogs
    that remember only non-secret endpoint URLs and redact tokens in `toString()`.
  - Scaffolded the `apps/stitcher/ios/` Flutter Runner target, added
    `packages/stitcher_ios/ios/stitcher_ios.podspec`, and added static iOS
    target validation tests (`packaging/tests/test_ios_target.py`).
  - Fixed `stitch-cli benchmark` fixture discovery to skip non-benchmark
    sub-manifests (`codecs`, `color-reference`, `opencv-reference`), updated
    `video_fixture_test.dart` to compare decoded PNG pixel samples across host
    FFmpeg/zlib versions, and passed all Rust, Flutter, Android host, packaging,
    fixture, Linux integration, receipt, and targeted LCOV coverage gates.
- Completed Stage 2 full-stack audit remediation and product-quality upgrades
  (2026-12-10):
  - **Schema v7, lossless WebP export & formats**: Bumped
    `PROJECT_SCHEMA_VERSION` to `"7"` (strict v6/v8 non-mutation rejection),
    added `ExportFormat::Webp` (lossless RGBA up to 16,383 px with
    `webpDimensionLimit` preflight), dropped unused `image/avif` to eliminate
    `ravif`/`rav1e`/`libfuzzer-sys` (`NCSA` SBOM violation), enforced PNG 3rd Ed
    `cICP > iCCP` precedence + Display P3 `cICP`, wired WebP EXIF/ICC metadata,
    hardened bounded ISO-BMFF `ispe`/`pitm`/`irot` AVIF/HEIF probing, clamped
    out-of-gamut BT.2020 channels before ACES tone mapping, and switched JPEG
    and PDF white-alpha compositing to linear light with row-buffered writes.
  - **Inpainting, procedural studio mockups & CLI**: Replaced naive
    boundary-interpolation removal with deterministic linear-light
    structure-guided Telea FMM + Criminisi 7×7 exemplar patch synthesis
    (`stitch_render::inpaint`, `32 + height` stripe invariance), upgraded
    rotated text/watermarks to inverse-sampled rendering and blur/pixelate to
    premultiplied sliding-window passes, replaced raster mockup placeholders
    with procedural high-DPI `tiny-skia` vector studio frames (`phone-portrait`,
    `tablet-landscape`, `browser-window`, `desktop-laptop`) shared via
    `BuiltInDeviceMockupCatalogService` with bounded `request_mockup_preview`
    and cancellable async `export_project_mockup`, and expanded `stitch-cli`
    with `project analyze`, `video`, `render --format webp` / override flags,
    `stitch --auto-order`/`--floating-mode`, and `group`/`mockup --json`.
  - **Alignment, grouping, floating controls & seam DP**: Replaced destructive
    4%/6% gray chrome overwrite with adaptive chrome-band masking + 2nd-pass
    fixed-tile-excluded NCC, deduplicated coarse candidates within 2 px,
    switched phase correlation to zero-padded Tukey-Hamming + tiled parallel
    FFT, fixed geometrically additive transitive scroll grouping, merged
    4-connected floating tiles with inter-frame residual expansion and feathered
    multi-frame reconstruction, upgraded seam DP to RGB+gradient+mask-aware
    flat `f32`/`i8` buffers, and cached consecutive video frame alignments.
  - **Bridge & lifecycle hardening**: Fixed `spawn_operation` self-deadlock on
    queue saturation, downgraded `export_project` render lock to read after
    preflight/save, reconciled `document.crop` on seam/analysis updates,
    replaced `async*` polling with `StreamController` + immediate cancellation
    and `commitWins` `OperationConsumer`, fixed `AppIndexRepository` retry
    recovery and `PlatformServiceBundle.dispose()`, hardened `project_access`
    symlink-safe locking, and added `.webp` + `Access` filtering + 32-watch cap
    in `watch.rs`.
  - **Registration Slate & Optical Teal UI/a11y/i18n/RTL overhaul**: Added
    `apps/stitcher/lib/design/{tokens,theme}.dart` (Light/Dark/System
    `ThemeMode`, tested WCAG 2.2 AA contrast invariants), Studio Composer
    dynamic viewport + focal zoom pill + desktop `MenuBar` (`>=1024px`),
    Annotation Editor `InteractiveViewer` zoom/pan + keyboard shortcuts +
    screen-invariant hit targets, Seam Editor arrow/Shift-arrow nudging +
    `Ctrl+Z` mask undo, logical directional layout (`EdgeInsetsDirectional` /
    `AlignmentDirectional`), 566-key EN/ES ARB parity with ICU `one`/`other`
    plurals, and refreshed goldens (plus `home_shell_desktop_dark.png`).
  - **Platform adapters**: Added Firefox W3C WebDriver BiDi web capture
    (`web_capture_bidi.dart`, real Firefox 161 loopback verified) alongside
    hardened Chromium CDP, real `/usr/bin/tesseract` OCR language discovery and
    line/paragraph TSV parsing, Wayland/X11/Windows live-capture & portal
    dialog fixes, SSRF/redirect-hardened Cloud Sync and Plugin Catalog
    (`listInstalled`/`uninstall`), Android `MediaProjection` non-recursive stop
    + aspect-preserving even dimensions + `ensureLegacyExportPermission`
    dispatch + native HEIF/AVIF transcoding + all 43/37 error codes, and iOS
    lazy project allocation + HEIC-to-PNG transcode + swipe-dismiss cleanup +
    structured `{assets, skipped}` diagnostics + index/temp/share services +
    Cargokit `rust-toolchain.toml` (`1.96.0`) pinning.
  - **CI, SBOM & packaging**: Upgraded all SHA-pinned Actions to Node-24
    releases, switched Windows default TSA to `https://timestamp.sectigo.com`,
    fixed `artifact_content_policy.py` binary string/PE/relative-symlink checks
    and `release.yml` 6-permission/Flatpak/AppImage/dry-run `-CAfile` paths,
    migrated AppStream XML to `<developer>` (0 deprecated-tag warnings),
    expanded `coverage_contract.json` to 9 LCOV reports (`validate_coverage.py`
    passing), and added `packaging/tests/test_windows_target.py`.

## 0.1.0 Metadata Baseline

The repository currently carries `0.1.0` product metadata. No signed `v0.1.0`
tag or public release is recorded in the current repository history.
