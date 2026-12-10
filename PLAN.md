# Cross-Platform Stitch Product and Architecture Plan

## 0. Status and Binding Decisions

This document contains both the target architecture and the delivery status of
the current worktree. Words such as "required" describe the target contract;
they do not mean that every platform journey or release artifact has already
been demonstrated.

Current evidence is deliberately narrower:

| Area | Current status and evidence |
| --- | --- |
| Rust engine and CLI | Implemented across the 5-crate workspace (schema v7, lossless WebP export, Display P3/cICP/ICC/PQ/HLG normalization, Telea FMM + Criminisi 7×7 inpainting, procedural `tiny-skia` studio mockups, upgraded alignment/grouping/floating/seam DP); deterministic fixture contracts are exercised by `stitch-cli benchmark fixtures/` (`6/6` categories) alongside `mockup`, `project analyze`, `video`, and `render --format webp`. |
| Ownership and bounded rendering hardening | Rust-owned annotation assets, staged project creation, strict placement/resource validation, shared render-budget reservations, premultiplied sliding-window blur/pixelate, inverse-sampled rotated text/watermarks, scaled-PDF page slicing, deadlock-free `spawn_operation`, read-locked export rendering, and crop reconciliation on seam/analysis updates have focused Rust evidence (`370` tests) plus passing Flutter analysis, app/package suites, and Linux real-engine journeys. |
| Annotation preview/export parity | The shared `fixtures/annotations/manifest.json` exercises every annotation type (including `GenerativeRemoval`), CJK text, crop offsets, overlap, effects, opaque redaction, and managed overlays. Rust renders it at 0.5x/1x/2x with crop-local region oracles; Flutter captures compact, expanded, and cropped editor goldens with the real managed overlay asset. Flutter effects are bounded editing approximations; Rust remains authoritative for export pixels. |
| Targeted coverage gates | `packaging/coverage_contract.json` validates 9 targeted LCOV reports (6 Dart + 3 Rust: app, Android, desktop, iOS, platform API, widgets, `stitch_core`/`stitch_render`/`stitch_formats`, `stitch_bridge`, and `stitch_cli`) with generated FRB/Drift/localization exclusions. All 9 local reports pass thresholds (`validate_coverage.py`); stable Rust uses line thresholds plus branch-sensitive tests because branch instrumentation requires nightly. |
| Linux application | Real-engine three-source editing/reopen journey, independent PNG, JPEG, lossless WebP, PDF, sliced-PNG, and procedural device-mockup artifact journeys, and SDR/PQ/HLG recording journeys (`8/8` passing in `apps/stitcher/integration_test/`). |
| Android application | Two host-driven API 34 journeys prove real permission denial, MediaStore discovery/import, managed Rust project creation/analysis, durable MediaStore export, reopen, and `ACTION_SEND`/`ACTION_SEND_MULTIPLE`; `android_smoke_test.dart` remains an independent initialization diagnostic; `./run_host_gate.sh both` (`:app:testDebugUnitTest` + `:app:lintDebug`, offline Cargokit on Rust `1.96.0`) passes locally. |
| Windows application | Adapter, debug build, package/signature smoke coverage, static `test_windows_target.py` checks, and a scheduled real-engine journey exist; hosted journey evidence is still pending. |
| Shared widgets and adapters | Package tests exist for Android (`20`), desktop (`94` passed / `1` skipped Chromium, including real Firefox WebDriver BiDi and real Tesseract OCR), iOS (`5`), platform API (`13`), and `stitcher_widgets` (`13`); CI runs all five suites from `apps/stitcher/` so the app lockfile is authoritative. |
| Recording import | Android uses the system decoder. Linux and Windows require user-installed `ffmpeg` and `ffprobe`; neither is bundled. Deterministic SDR/PQ/HLG fixtures, desktop staging/selection journeys, and API 34 Android SDR/cleanup evidence are checked in; the Android API 34 system decoder reports typed limitations for the HDR fixtures. |
| Distribution | Version, recipe, release-asset, exact-fingerprint signer, security-baseline, SHA-pinned Node-24 workflow, exact 6-permission Android/certificate, package-metadata, bounded artifact-content, deterministic CycloneDX 1.5 SBOM/license (`507` components, `0` violations), commit-bound provenance, Gradle-lock, and offline-Cargokit (`1.96.0`) contracts are statically and locally validated. Resolving the account-level GitHub Actions `owner invocation blocked` state, production signer enrollment, GitHub-side branch/environment/private-reporting settings, hosted package/attestation evidence, and a signed release tag remain open; store publication is not claimed. |
| Expanded product capabilities | All planned Phase 8/9 capabilities and Stage 2 hardening upgrades are implemented and locally verified across Rust, Flutter, Android host, iOS target/adapter, packaging, coverage, and Linux real-engine suites (machine-checked in [capability evidence matrix](packaging/capability_matrix.json)): Android `MediaProjectionForegroundService` (with non-recursive stop, aspect-preserving dims, 6-permission allowlist), Wayland `xdg-desktop-portal` ScreenCast + PipeWire GStreamer (`gst-launch-1.0`) / X11 & Windows graceful `'q\n'` `ddagrab`/`gdigrab` live capture, Chromium CDP + Firefox W3C WebDriver BiDi (`web_capture_bidi.dart`) web capture (real Firefox 161 loopback verified), real `/usr/bin/tesseract` OCR language discovery + TSV parsing, procedural `tiny-skia` studio device mockups (`phone-portrait`, `tablet-landscape`, `browser-window`, `desktop-laptop`) via shared `BuiltInDeviceMockupCatalogService`, Telea FMM + Criminisi 7×7 `GenerativeRemoval` inpainting, lossless WebP decode/export (without `image/avif` bloat) + bounded AVIF/HEIF boundaries, SSRF/redirect-hardened runtime-configurable HTTPS Cloud Sync & Plugin Catalog (`listInstalled`/`uninstall`), `apps/stitcher/ios/` Runner + `stitcher_ios` Photos/storage/index/share bundle, and the OpenCV reference harness. Remaining open items are strictly external: physical Android device profiling/live-capture/HDR, native Windows/macOS/iOS runs, a local Chromium binary for the real Chromium CDP loopback run, hosted CI/signing/attestation, and store publication. |

### No-Migration Policy

`project.json` is the portable document and accepts exactly the current
`PROJECT_SCHEMA_VERSION`. A schema change bumps that version, requires all
persisted fields, rejects old, future, unknown, and malformed documents without
mutating them, and adds rejection tests. Migrations are not part of this
project. `project.json.recovery` is the previous valid save, not a migration
source.

The Drift database is a disposable recent-project/settings/watched-folder/
export-preset index. An incompatible index may be quarantined and rebuilt; it
must never become an alternate project format or route Rust outside managed
storage. New document fields therefore require a schema decision and fixture
evidence, not a compatibility fallback.

### Recording Backend Requirement

Recording import is complete on a platform only when its media backend is
available and the adapter can produce a bounded, ordered set of normalized
frames with quota, cancellation, and cleanup behavior. Android uses the
platform media decoder. Desktop builds discover `ffmpeg` and `ffprobe` beside
the application, on `PATH`, or through `STITCHER_FFMPEG` and
`STITCHER_FFPROBE`; the app hides the control when they are unavailable. The
desktop binaries are an installation prerequisite, not a bundled dependency.

Live screen capture is a separate capability from recording import. It must
use a bounded adapter and must not silently inherit the recording-import
backend's resource or permission assumptions.

The refined plan should center on a strict boundary: **Flutter owns the product experience; Rust owns every operation involving full-resolution image data; small platform adapters handle galleries, folders and sharing.**  
That gives Android, Windows and Linux the same stitcher and editor instead of three implementations that gradually drift apart.  
## 1. Product parity contract (target)
“Cross-platform” should mean the core workflow is equally capable everywhere:  

| Capability | Android | Windows | Linux |
| ------------------------------------- | ------------- | ------------ | ------------ |
| Manual image import | Required | Required | Required |
| Automatic recent-screenshot grouping | Required | Required | Required |
| Smart vertical stitching | Required | Required | Required |
| Manual seam correction | Required | Required | Required |
| Plain vertical/horizontal composition | Required | Required | Required |
| Annotation and redaction | Required | Required | Required |
| PNG/JPEG/PDF/sliced export | Required | Required | Required |
| Project recovery | Required | Required | Required |
| Existing screen-recording import | Required | Required | Required |
| Live screen capture | Required | Required | Required |
| Native share integration | Native intent | OS-dependent | OS-dependent |

The table is a target parity contract, not a claim that the current evidence
already covers every cell. Recording import and live capture count as
available only when their platform backend requirement is met. iOS is an
additional supported intake target, and the expanded capabilities below are
part of the product completeness checklist even when their provider receipts
are still external.
  
Automatic discovery will differ internally:  
* Android queries MediaStore.  
* Windows scans and watches configured screenshot folders.  
* Linux resolves XDG directories and watches user-selected folders.  
The resulting grouping, matching and editing behavior remains identical because all three feed the same Rust engine.  
## 2. Architecture  
```
Flutter application
├── Adaptive mobile/desktop UI
├── Project and editor state
├── Settings and persistence
├── Platform capability interface
└── Rust bridge
        ↓
Rust engine
├── Image ingestion
├── Screenshot grouping
├── Pair alignment
├── Floating-UI detection
├── Seam selection
├── Annotation rendering
├── Tiled compositing
└── Export

Platform adapters
├── Android MediaStore, MediaProjection, and intents (`stitcher_android`)
├── Windows folders, shell integration, and capture (`stitcher_desktop`)
├── Linux XDG folders, portals, PipeWire, and capture (`stitcher_desktop`)
└── iOS Photos intake, managed storage, and sharing (`stitcher_ios`)

```
Portability should be enforced structurally:  
* No Platform.isAndroid checks inside feature or UI logic.  
* Flutter plugins may only appear inside platform-adapter packages.  
* Rust never receives Android content URIs or Windows shell objects.  
* The image engine never calls Flutter.  
* Full-resolution image buffers do not cross the Dart–Rust boundary.  
* Every optional OS feature is represented by a capability flag.  
## 3. Repository layout  
```
stitcher/
├── apps/
│   └── stitcher/
│       ├── lib/
│       │   ├── application/
│       │   ├── design/
│       │   ├── features/
│       │   └── main.dart
│       ├── android/
│       ├── ios/
│       ├── linux/
│       └── windows/
│
├── packages/
│   ├── stitcher_domain/
│   ├── stitcher_platform_api/
│   ├── stitcher_android/
│   ├── stitcher_desktop/
│   ├── stitcher_ios/
│   └── stitcher_widgets/
│
├── crates/
│   ├── stitch_core/
│   ├── stitch_formats/
│   ├── stitch_render/
│   ├── stitch_bridge/
│   └── stitch_cli/
│
├── fixtures/
│   ├── ordinary-scrolls/{light,dark}/
│   ├── floating-controls/
│   ├── liquid-glass/
│   ├── repeated-content/
│   ├── patterned-backgrounds/
│   ├── annotations/
│   ├── codecs/
│   ├── color-reference/
│   ├── export-formats/
│   ├── opencv-reference/
│   └── video/
│
├── packaging/
│   ├── linux/  windows/  fdroid/  signing-keys/  store/  tests/
│   └── *.py  capability_matrix.json  coverage_contract.json  feature_contract.json
│
└── .github/workflows/
    ├── checks.yml
    ├── benchmark.yml
    └── release.yml

```
The CLI is a first-class application, not a disposable debugging script:  
```
stitch-cli inspect shot-01.png shot-02.png
stitch-cli group screenshots/ --json
stitch-cli stitch screenshots/ --output result.webp --format webp --auto-order
stitch-cli project analyze my-project/ --json
stitch-cli render my-project/ --output result.webp --format webp
stitch-cli mockup --input my-project/ --preset desktop-laptop --output framed.png
stitch-cli video frames/ --json
stitch-cli benchmark fixtures/ --json
stitch-cli compare actual.png expected.png

```
This lets you develop almost the entire hard part directly on CachyOS without running Flutter.  
## 4. Normalized ingestion  
Platform media APIs should resolve their assets into a portable workspace before processing.  
For example, Android returns content:// URIs that Rust cannot safely treat as paths. The Android adapter should copy or stream each selected asset into an app-managed project directory, preserving relevant metadata in a manifest.  
```
projects/{project-id}/
├── project.json
├── sources/
│   ├── {content-hash}.png
│   └── {content-hash}.png
├── thumbnails/
├── analysis/
│   ├── descriptors/
│   ├── masks/
│   └── joins.json
├── previews/
└── exports/

```
Each source record should contain:  
```
{
  "id": "asset-uuid",
  "contentHash": "sha256:...",
  "localPath": "sources/abc.png",
  "originalReference": "platform-specific opaque string",
  "capturedAtUtc": "2026-07-21T13:42:16Z",
  "width": 1179,
  "height": 2556,
  "orientation": 1,
  "mimeType": "image/png",
  "sourcePlatform": "android"
}

```
The opaque original reference is used only by the platform adapter—for example, when offering to delete the source. Rust uses the normalized local file.  
Benefits:  
* identical behavior on every platform;  
* resumable work;  
* projects remain editable if the original moves;  
* no dependence on gallery APIs during export;  
* later iOS support becomes another ingestion adapter;  
* fixtures can use the exact same project format.  
Copying large sources consumes storage, so the settings should allow either:  
* managed project copies, safest and default;  
* referenced desktop files, lower storage use but vulnerable to moving/deletion.  
## 5. Project document and persistence  
The project document has a no-migration policy. Loaders accept only the exact
current schema version and reject incompatible or malformed documents without
writing a replacement. Recovery restores the previous valid document; it does
not translate an old schema. The application index is disposable and may be
rebuilt independently.

Use two layers:  
**Portable project document**  
project.json is the authoritative editable document:  
* ordered source assets;  
* global canvas positions;  
* seam choices;  
* floating-control masks;  
* crop settings;  
* annotations;  
* export settings;  
* engine/schema version.  
It should be serializable with Serde and readable by both Dart and Rust.  
**Application index**  
Use Drift/SQLite only for:  
* recent-project list;  
* display names;  
* thumbnail locations;  
* last-opened timestamp;  
* processing state;  
* application settings;  
* watched folders.  
This prevents SQLite from becoming a hidden, platform-dependent project format. A project folder can be zipped, backed up or opened by the CLI.  
All project writes should use:  
1. write new document to a temporary file;  
2. flush it;  
3. atomically replace the previous document;  
4. retain one recovery copy.  
## 6. Dart–Rust boundary  
Use flutter_rust_bridge, but keep the public interface narrow and versioned.  
Representative operations:  
```
createProject(sourcePaths, metadata) → ProjectSummary
analyzeProject(projectId, options) → analysis progress stream
requestPreview(projectId, maxSize) → preview path
requestSelectedSeamPreview(projectId, seamId) → bounded seam preview
updateSeam(projectId, seamId, adjustment) → SeamResult
updateAnnotations(projectId, annotations) → revision
exportProject(projectId, destination, options) → progress stream
cancelOperation(operationId)

```
Do not return complete full-resolution images as Uint8List.  
For previews:  
* initially render a bounded preview image, perhaps no more than 4096 pixels on its longest dimension;  
* render full-resolution crops for seam inspection;  
* introduce a tile API only when extremely long images make the bounded preview insufficient.  
Every long-running call needs:  
* operation ID;  
* progress events;  
* cancellation;  
* structured failure type;  
* no assumptions about which Flutter screen initiated it.  
## 7. Rust crates  
```
stitch_core

```
Pure algorithm and document geometry:  
* grouping;  
* preprocessing;  
* registration;  
* confidence;  
* floating-control detection;  
* sequence solving;  
* seam placement.  
It should not know about Flutter, Android, windowing or file dialogs.  
```
stitch_formats

```
* image decode;  
* metadata normalization;  
* PNG/JPEG encoding;  
* PDF generation;  
* sliced exports;  
* color conversion.  
```
stitch_render

```
* tiled canvas;  
* source compositing;  
* masks;  
* annotations;  
* borders;  
* device frames;  
* previews.  
```
stitch_bridge

```
The only crate that depends on flutter_rust_bridge. It translates portable Rust types into FFI-friendly types.  
```
stitch_cli

```
Uses the same crates as the application and adds:  
* fixture execution;  
* visual diagnostics;  
* benchmarks;  
* parameter sweeps;  
* expected-output comparisons.  
## 8. Rust dependency policy  
Start with a relatively small set:  
```
image
png
rayon
rustfft
serde
serde_json
uuid
sha2
thiserror
tracing
notify
tiny-skia

```
Likely responsibilities:  
* image: common decoding and image representation, including JPEG and lossless WebP encoding (`features = ["png", "jpeg", "webp"]`; the unused `avif` feature is intentionally excluded to avoid `ravif`/`rav1e`/`libfuzzer-sys` `NCSA` license bloat while pure-Rust ISO-BMFF probing preserves typed AVIF/HEIF boundaries);
* rayon: pairwise and tile parallelism;  
* rustfft: phase correlation;  
* notify: Windows/Linux directory monitoring;  
* tiny-skia: portable annotation and shape rendering;  
* png/image's JPEG encoder: controlled export.  
The implementation may satisfy the sketched `jpeg-encoder` role through the `image` crate's JPEG encoder instead of adding a second JPEG dependency. Dependencies listed here are a policy sketch, not a requirement to retain unused crates.  
**OpenCV policy**
The production alignment pipeline remains pure Rust, but the independent OpenCV
reference harness is a binding research deliverable for regression comparison.
It must remain outside production builds, use bounded fixtures, and emit a typed
unavailable receipt when the optional Python/OpenCV runtime is not installed.
The harness is not allowed to become a second production implementation or to
move OpenCV types into the core API. If a future Rust-side comparison is useful,
keep it behind an optional Cargo feature:
```
[features]
opencv-reference = ["opencv"]

```
The core API must not expose OpenCV types.  
## 9. Screenshot grouping pipeline  
Automatic grouping should work identically once assets are ingested.  
**Candidate filters**  
* capture-time proximity;  
* matching width, height and orientation;  
* similar color/profile properties;  
* screenshot-like dimensions;  
* visual evidence of overlap.  
Time is only a prior. A group should be split when the visual matcher cannot establish a plausible transition.  
**Pair graph**  
For each likely sequence:  
1. Compare nearby candidate pairs.  
2. Assign directional overlap scores.  
3. Construct a weighted graph.  
4. Find the highest-confidence ordered path.  
5. Leave ambiguous assets ungrouped.  
6. Store rejected alternatives for debugging.  
This allows screenshots taken slightly out of order to be repaired automatically.  
## 10. Alignment pipeline  
**Preprocessing**  
* normalize EXIF orientation;  
* convert matching copies to sRGB luminance;  
* create multiscale pyramids;  
* calculate gradients and local entropy;  
* divide the image into tiles;  
* initially mask likely status/navigation areas.  
Final rendering always uses the original-resolution sources.  
**Coarse match**  
Because screenshots should differ primarily by vertical translation:  
* perform phase correlation;  
* compare gradient strips over plausible overlap heights;  
* keep multiple candidate offsets;  
* reject horizontal shifts beyond a small tolerance.  
**Local motion field**  
For every sufficiently detailed tile:  
* estimate its local displacement;  
* classify it as scrolling content, fixed viewport UI or unreliable;  
* choose the dominant document displacement robustly;  
* exclude zero-motion floating controls from the global match.  
This is the central defense against X’s post button, PiP tabs, floating toolbars and translucent glass elements.  
**Fine match**  
Search around the coarse offset at full resolution using:  
* normalized correlation;  
* gradient similarity;  
* local structural comparison;  
* best-versus-second-best margin;  
* robust tile consensus.  
**Confidence**  
Return a structured result:  
```
{
  "offsetY": 684,
  "offsetX": 0,
  "confidence": 0.982,
  "ambiguity": 0.014,
  "overlapHeight": 932,
  "contentCoverage": 0.78,
  "fixedOverlayCoverage": 0.06,
  "status": "accepted"
}

```
Possible statuses:  
* accepted;  
* reviewRecommended;  
* rejectedInsufficientOverlap;  
* rejectedAmbiguous;  
* rejectedUnrelated;  
* rejectedUnsupportedGeometry.  
The application must never silently turn a rejected match into a composite.  
## 11. Floating-control reconstruction  
Once screenshots share document coordinates:  
1. Track tiles that remain fixed in viewport coordinates.  
2. Expand their masks to include shadows, blur and refraction.  
3. Search other frames for an unobstructed view of the underlying content.  
4. Reconstruct the region from the clearest alternate source.  
5. Expose the decision in the seam editor.  
User modes:  
* remove repeated floating controls;  
* keep one representative control;  
* preserve everything;  
* manually paint ignore/keep masks.  
This logic lives entirely in Rust and therefore behaves identically on every platform, even when processing iPhone screenshots on Windows.  
## 12. Rendering and memory  
A long result should never require allocating one enormous RGBA buffer.  
Use stripe-based rendering:  
```
Output canvas
├── render rows 0–1023
├── write encoded rows
├── discard stripe
├── render rows 1024–2047
└── continue

```
Maintain a configurable memory budget:  
* Android default: conservative;  
* desktop default: larger;  
* no behavior change beyond performance.  
The renderer should:  
* decode only intersecting source regions where possible;  
* keep a bounded source cache;  
* process stripes in document order;  
* apply seams, masks and annotations per stripe;  
* stream output to a temporary file;  
* atomically move it to the destination after successful completion.  
PNG is the default because screenshot text benefits from lossless encoding. JPEG is the lossy option (65,535-pixel axis preflight, `jpegDimensionLimit`) with linear-light white-alpha compositing for both unscaled and scaled outputs (matching PDF flattening). Project schema v7 adds lossless RGBA `ExportFormat::Webp` (16,383-pixel axis preflight, `webpDimensionLimit`) with both streaming unscaled and scaled export paths. `stitch_render::mockup` renders procedural high-DPI `tiny-skia` vector studio frames (`phone-portrait` 800×1600, `tablet-landscape` 1600×1120, `browser-window` 1600×1120, `desktop-laptop` 1800×1160) with `BlendMode::Clear` transparent screen cutouts, bounded preview (`request_mockup_preview`, `<= 800` px), and cancellable async export (`export_project_mockup`), sharing exact geometry with `BuiltInDeviceMockupCatalogService`. AVIF and HEIF remain explicit typed-unavailable codec boundaries in pure Rust (`avif_decoder_unavailable` / `heif_decoder_unavailable`) with bounded ISO-BMFF `ftyp`/`ispe`/`pitm`/`irot` probing, while Android and iOS adapters transcode AVIF/HEIF through device-native decoders when available and report typed unavailability otherwise. Until a native Rust decoder is added, no path silently trusts a filename or relabels one codec as another.
For outputs exceeding practical image-viewer limits, recommend:  
* image slices;  
* multipage PDF;  
* reduced scale;  
* original-size export with a compatibility warning.  
## 13. Annotation model  
Annotations need a platform-neutral schema:  
```
Text
Line
Arrow
Rectangle
Ellipse
FreehandPath
Highlight
BlurRegion
PixelateRegion
SolidRedaction
GenerativeRemoval
ImageOverlay
Watermark

```
Coordinates are stored in document pixels, not Flutter logical pixels. `GenerativeRemoval` runs deterministic linear-light premultiplied structure-guided Telea FMM + Criminisi 7×7 exemplar patch synthesis (`crates/stitch_render/src/inpaint.rs`) with `32 + height` stripe padding for bit-for-bit stripe-boundary invariance, zero network calls, and strict `ByteBudgetReservation` accounting. Rotated text and text watermarks use inverse-sampled `tiny-skia` rendering (zero forward-mapping holes); blur uses two-pass premultiplied sliding-window averaging and pixelate uses premultiplied block averaging.
Flutter draws lightweight interactive previews while dragging. Rust performs authoritative final rendering using the same geometry. Bundle an export font such as Inter or Noto Sans so text exports do not change across operating systems.  
The checked-in annotation contract is exercised at 0.5x, 1x, and 2x by the
Rust renderer, including exact opaque-redaction and crop-local region checks
for CJK ink, blur halos, document-anchored pixelation, and managed overlays.
Flutter captures compact, expanded, and non-zero-crop editor goldens from the
same document and managed overlay asset. The two renderers are compared
through shared document-space region oracles rather than a misleading
whole-image byte threshold: Flutter uses bounded responsive preview effects,
while Rust owns final color/effect/export fidelity.
## 14. Flutter application structure  
Feature modules (`apps/stitcher/lib/`):
```
design/
├── tokens.dart          # Registration Slate & Optical Teal palette, type, spacing, motion tokens
└── theme.dart           # Shared light/dark Material 3 ThemeData (WCAG 2.2 AA contrast invariants)

features/
├── onboarding/
├── automatic_discovery/
├── project_browser/
├── manual_import/
├── composer/            # Dynamic responsive canvas, focal zoom pill, desktop MenuBar (>=1024px)
├── seam_editor/         # LTR nudge pad, arrow/Shift-arrow nudging, Ctrl+Z mask undo
├── annotation_editor/   # InteractiveViewer zoom/pan, keyboard shortcuts, screen-invariant handles
├── export/              # PNG/JPEG/WebP/PDF/sliced export, 65,535/16,383 preflight cards, commitWins
├── settings/            # Light/Dark/System ThemeMode, watched folders, memory budget
├── tools/               # Live capture, web capture, OCR, procedural mockups, cloud sync, plugins
└── shared/              # Desktop drag-and-drop overlay and shared feature widgets
```
The UI uses the **Registration Slate & Optical Teal** design system (`apps/stitcher/lib/design/{tokens,theme}.dart`) with tested WCAG 2.2 AA contrast ratios (`>= 4.5:1` text, `>= 3.0:1` UI borders) in both Light and Dark themes, reduced-motion respect (`StitcherMotion.duration`), logical directional geometry (`EdgeInsetsDirectional`/`AlignmentDirectional`, keeping physical LTR only on directional canvas nudge controls), and full ICU `one`/`other` pluralization across English and Spanish (566 synchronized ARB keys).
Use Riverpod for:  
* current project;  
* platform capabilities;  
* import state;  
* processing operations;  
* cancellation;  
* export state;  
* settings.  
Use Drift for the application index and watched folders.  
Use Flutter’s built-in animation system for:  
* screenshot fan-in;  
* stack-to-document transition;  
* seam acceptance;  
* preview expansion;  
* export progress;  
* responsive pane transitions.  
Avoid making the desktop app a stretched phone interface.  
**Mobile layout**  
* automatic result on launch;  
* bottom control bar;  
* gesture-driven image navigation;  
* touch-friendly seam controls;  
* system share intent.  
**Desktop layout**  
* source rail on the left;  
* document canvas in the center;  
* properties/joins on the right;  
* drag-and-drop;  
* keyboard shortcuts;  
* wheel zoom;  
* pixel nudging with arrow keys;  
* menu commands and Save As.  
Both layouts use the same controllers and project state.  
## 15. Platform services  
Define interfaces in stitcher_platform_api:  
```
abstract interface class MediaDiscoveryService {}
abstract interface class ImportService {}
abstract interface class ExportDestinationService {}
abstract interface class ShareService {}
abstract interface class FolderWatchService {}
abstract interface class OpenLocationService {}
abstract interface class PlatformCapabilities {}

```
Feature code asks for capabilities:  
```
canDiscoverScreenshots
canWatchFolders
canReceiveSharedImages
canShareFiles
canOpenContainingFolder
canDeleteOriginalAssets
canImportPhotos
canImportVideo
canLiveCapture
canCaptureWebPages
canOcr
canUseDeviceMockups
canCloudSync
canInstallPlugins
hasConstrainedMemory
requiresExportFinalization
canExportSlicedImages
```
`BuiltInDeviceMockupCatalogService` lives in `stitcher_platform_api` and is wired across Desktop, Android, and iOS. Services that hold streams or HTTP clients implement `DisposablePlatformService` and are cleaned up through `PlatformServiceBundle.dispose()`. Unsupported controls are removed or replaced with the closest useful workflow. This is cleaner than showing broken controls.
## 16. Android adapter  
Use the custom Kotlin MediaStore platform plugin documented in `apps/stitcher/android/METHOD_CHANNEL.md`. It replaces the earlier `photo_manager` sketch and owns ordinary media access plus optimized screenshot discovery.  
Responsibilities:  
* request modern media permissions;  
* handle limited photo access;  
* query recent images through MediaStore;  
* identify screenshot buckets and relative paths;  
* observe changes while the app is running;  
* receive ACTION_SEND and ACTION_SEND_MULTIPLE;  
* copy content URIs into project storage;  
* save exports through MediaStore;  
* request source deletion through supported system flows;  
* share exported files with FileProvider.  
Automatic processing should occur on launch or foreground. Do not promise continuous background scanning; Android increasingly restricts background activity, and a screenshot stitcher does not warrant a persistent service.  
## 17. Windows adapter  
Responsibilities:  
* resolve Known Folders;  
* allow watched-folder selection;  
* monitor with Rust notify;  
* handle file-open associations;  
* provide native Open/Save dialogs;  
* copy or reference sources;  
* open Explorer with an export selected;  
* integrate with Windows sharing where sensible;  
* support clipboard image import.  
Build Windows artifacts on a Windows GitHub Actions runner rather than trying to cross-compile from Linux.  
## 18. Linux adapter  
Responsibilities:  
* read XDG user directories;  
* offer presets for common screenshot locations;  
* require the user to confirm watched folders;  
* monitor accessible folders with notify;  
* support X11 and Wayland desktops;  
* use native/portal file dialogs;  
* support drag-and-drop;  
* open the export using the default application;  
* reveal it in the desktop’s file manager when possible;  
* support clipboard image import.  
Native file sharing on Linux is OS- and desktop-dependent; when unavailable, export plus open/reveal is the supported capability-driven fallback.  
For Flatpak:  
* use portals for file selection;  
* limit filesystem permissions;  
* explain when a watched folder needs explicit access.  
For your CachyOS development build, run unsandboxed first. Add Flatpak restrictions after the workflow is stable.  
## 19. Screen-recording and capture strategy
Video import and live capture are separate recording targets.
The backend requirement is explicit rather than interchangeable packaging
speculation:

* Android uses the system media decoder and stages bounded normalized frames.
* Linux and Windows require user-installed `ffmpeg` and `ffprobe`, discovered
  beside the application, on `PATH`, or through `STITCHER_FFMPEG` and
  `STITCHER_FFPROBE`.
* FFmpeg is not bundled by this repository or its release packages.
* A platform must report the capability only when the backend is available and
  its adapter enforces frame-count and byte quotas, cooperative cancellation,
  ordered timestamps, and failure cleanup.

The shared workflow after staging should:

* estimate scrolling motion;
* remove duplicates;
* select keyframes with healthy overlap;
* detect direction changes and pauses; and
* feed selected frames into the ordinary screenshot engine.

Checked-in recording evidence now covers the bounded workflow end to end:

* `fixtures/video/manifest.json` records deterministic SDR, PQ, and HLG source
  metadata, hashes, timestamps, expected selected-frame indices, forward and
  reverse segments, pause/direction-change boundaries, and tone-mapped HDR
  probe pixels.
* The desktop adapter journey stages all three fixtures through the real
  `ffmpeg`/`ffprobe` path, asserts the exact timestamp contract, exercises
  quota, cooperative cancellation, malformed input, and cleanup, then feeds
  the staged frames into the real Rust selector.
* The Linux recording journey proves the shared selector's exact selected
  frames, direction segments, and pause/direction-change boundaries for SDR,
  PQ, and HLG. The Rust format test proves the committed HDR probes enter the
  sRGB working space with the recorded pixels.
* The API 34 Android host journey decodes the SDR fixture through the native
  system decoder, proves nine normalized frames and complete temporary cleanup,
  and records typed `video_decode_failed` limitations for PQ and HLG on that
  emulator image. This is an explicit platform capability result, not a fake
  success or a claim that Android HDR decoding is universally available.

Live capture adapters:
* Android: `MediaProjectionForegroundService` (`foregroundServiceType="mediaProjection"`, aspect-preserving even dimensions, H.264 MP4 to app cache);
* Windows: FFmpeg `ddagrab` with `gdigrab` fallback and graceful `'q\n'` stdin finalization;
* Linux: `xdg-desktop-portal` ScreenCast D-Bus negotiation + PipeWire GStreamer (`gst-launch-1.0 -e pipewiresrc` with `x264enc`/`openh264enc`/`vp8enc` probing) on Wayland, and FFmpeg `x11grab` with `'q\n'` stdin finalization on X11.
Each produces a normal video or frame stream consumed by the shared Rust pipeline.  

Desktop web-page capture supports both Chromium-family browsers (CDP over loopback WebSocket with exact `--remote-allow-origins`, `captureBeyondViewport`, and no `--no-sandbox`) and Firefox (W3C WebDriver BiDi via `web_capture_bidi.dart`, auto-selected when Chromium is absent and Firefox is available). Desktop OCR wraps user-installed `tesseract` with `--list-langs` language discovery, flag-injection protection, cancellation, and line/paragraph-preserving TSV parsing.
## 20. Testing strategy
**Rust and CLI evidence**
* unit, property, malformed-document, cancellation, and rendering tests live with the Rust crates;
* `fixtures/test_manifests.py` checks the checked-in fixture contract without building the engine;
* `stitch-cli benchmark fixtures/ --json` is the deterministic grouping, alignment, seam, and output gate;
* `stitch-cli benchmark --release-timing` is the separate warmed release
  evidence command: serial warm-ups are excluded, each stage and total reports
  median/p90/p95/MAD, Linux reports process `VmRSS`/`VmHWM` semantics, and
  `--cancel-probe` reports a separate typed-cancellation latency distribution;
* schema-2 baseline comparison is one-sided and statistical across timing, RSS,
  and cancellation summaries, but remains advisory because runner frequency
  and contention are not correctness signals. Historical schema-1 baselines
  remain readable for the correctness workflow.
* `packaging/coverage_contract.json` validates targeted app, adapter, and Rust
  LCOV reports while excluding generated FRB, Drift, and localization sources;
  stable Rust line reports are paired with explicit branch-sensitive tests.
* `packaging/verify_android_package.py` checks one exact APK/AAB signer digest,
  package identity/version/ABI/permission set, and bounded archive content;
  `verify_release_assets.py` checks desktop build metadata and the same content
  policy for final archives, while the release workflow checks extracted
  AppImage/Flatpak trees before publication.

**Current fixture evidence**
The checked-in set covers light and dark interfaces, fixed and floating UI,
translucent controls, repeated content, custom backgrounds, partial overlap,
status-bar changes, scrollbars, out-of-order sources, mixed resolutions, and a
deterministic 5,000-row export source used to validate PNG/JPEG/PDF/sliced
artifact boundaries. The annotation set adds an all-types document with
crop-local region checks and reuses deterministic patterned/liquid assets; its
manifest is checked independently and its Rust render is exercised at
0.5x/1x/2x. The recording set is the other special case: its source videos
and probe PNGs live under `fixtures/video/` and are checked by the manifest
test.

**Flutter and package evidence**
* app tests cover responsive layouts, golden captures, project recovery, import/export state, seam editing, and accessibility semantics;
* `packages/stitcher_widgets/test/stitcher_widgets_test.dart` covers breakpoint, width constraint, and live-region behavior;
* adapter tests cover Android, desktop, platform API, folder, dialog, storage, clipboard, and video contracts.
* The coverage job reruns the app and adapter suites with one Flutter test
  process, emits branch-aware LCOV, and validates the selected thresholds with
  `packaging/validate_coverage.py`.

**Integration evidence**
* Linux runs `app_journey_test.dart` through three-source editing/reopen,
  `export_formats_journey_test.dart` as four independent real-engine PNG,
  JPEG, PDF, and sliced-PNG artifact journeys, and
  `video_recording_journey_test.dart` through real desktop staging and Rust
  selection for SDR/PQ/HLG fixtures. Flutter annotation editor tests capture
  the shared all-types fixture at compact, expanded, and cropped layouts;
  Rust `stitch_render` tests provide the authoritative 0.5x/1x/2x region
  contract and seam-band assertions;
* Android runs two API 34 host-driven journeys: deterministic denial of the real system photo-access prompt with actionable UI evidence, then MediaStore seeding, contract-v2 negotiation, real managed project analysis, durable MediaStore export, reopen, and genuine `ACTION_SEND`/`ACTION_SEND_MULTIPLE` intake with duplicate suppression and post-analysis acknowledgement. The native evidence seam is read-only and disabled for non-debuggable packages;
* Windows CI now schedules the same real-engine journey on a Windows runner;
  local evidence is unavailable on Linux and the first hosted run remains a
  release-readiness checkpoint.
* Android also runs `android_video_recording_test.dart` through a host driver:
  the API 34 emulator proves native SDR staging and cleanup while preserving a
  typed HDR decoder limitation when that system image cannot decode PQ/HLG.
* A separate serial physical-device runner lives at
  `packaging/run_android_memory_evidence.py`. Its debug-only token-gated
  sampler records process PSS, Dalvik/native heap, `/proc` RSS/high-water
  values, device memory, and bounded export/recording cleanup workloads. The
  host rejects emulator-only targets and emits a schema-1
  `physical_device_unavailable` receipt for an empty or unusable device list; a
  typed unavailable receipt is not a physical measurement and does not check
  the release item until a real device run exists.

**CI**  
Pull requests run bounded Rust gates, static package/release validation,
fixture correctness, Flutter analysis/tests, all local adapter and widget
package tests, Linux build/integration, Android host/lint and debug package
checks, Android API 34 permission/product journeys, and Windows build/package/
integration smoke. Release artifact builds and publication are separate from
pull-request validation and
require the release workflow's dry-run or signed-tag path.

## 21. Delivery Sequence and Status

| Milestone | Status in the current worktree |
| --- | --- |
| 1. Linux-first engine laboratory | Substantially complete for the current product: workspace, CLI, decoding, matching, portable projects, fixtures, and CI exist. The separate OpenCV research harness is a binding Phase 8 research artifact kept outside production; a fixture viewer remains optional. |
| 2. Manual desktop stitcher | Implemented in the Linux application and covered by the real-engine journey; further release evidence remains separate from feature implementation. |
| 3. Robust multi-image engine | Implemented in the Rust engine with ordering, multiscale matching, confidence gating, floating-overlay handling, tiled rendering, and recovery tests. Performance claims still require controlled evidence. |
| 4. Android parity | Adapters cover MediaStore discovery/import, share input, save/share, mobile UI, and system-decoded recording import. API 34 emulator journeys now prove denial UX and the full MediaStore/project/export/reopen/share-intent workflow; the bounded physical-memory runner exists, but physical-device profiling remains open until a device receipt exists. |
| 5. Windows parity | Adapters, watched folders, file associations, desktop integration, build, package smoke, and a scheduled real-engine journey exist. Hosted journey evidence and a hosted final-SHA timing run remain open. |
| 6. Product tools | Annotations, redaction/blur/pixelation, borders/watermarks, PDF, sliced export, presets, and source cleanup are implemented in code and tests; the shared annotation fixture now covers preview/export parity regions and crop transforms, and targeted coverage gates cover the high-risk product/control paths while release acceptance still depends on hosted evidence. |
| 7. Recording import | Deterministic SDR/PQ/HLG fixtures, desktop quota/cancellation/cleanup and Rust-selection journeys, API 34 Android SDR staging evidence, and the bounded Android memory receipt path are implemented. Linux and Windows require user-installed `ffmpeg` and `ffprobe`; hosted Windows execution, physical-device memory evidence, and Android HDR decoder coverage beyond the pinned emulator remain open. |
| 8. Distribution hardening | Recipe/version/signature validators, exact-fingerprint signer policy, CODEOWNERS/security baseline, release environments, release assets, dry-run workflow, privacy documentation, package smoke checks, deterministic CycloneDX SBOM/license policy, commit-bound checksum provenance, GitHub attestation wiring, committed Android Gradle locks, denied-network Cargokit/F-Droid controls, stable store metadata, AppStream/Flatpak policy, AUR `.SRCINFO`, monotonic MSIX mapping, a self-contained bounded Android host-gate wrapper, and debug-info rejection/memory-bounded Linux packaging exist. Production signer enrollment, GitHub-side protection/reporting settings, hosted package/attestation evidence, native clean installs/upgrades, provider ownership, and store publication are not claimed; migration testing is replaced by schema rejection and recovery testing under the no-migration policy. |
| 9. Expanded product capabilities & Stage 2 hardening | Code implementation and local verification complete; external device/platform/hosted receipts remain open. Shared bounded contracts (`BuiltInDeviceMockupCatalogService`, `DisposablePlatformService`, `ServiceCancellationToken`), Flutter Tools exposure with Registration Slate & Optical Teal UI/WCAG 2.2 AA/RTL/ICU-plural polish, schema v7 + lossless `ExportFormat::Webp` export (dropping unused `image/avif` `NCSA` bloat), deterministic Telea FMM + Criminisi 7×7 `GenerativeRemoval` inpainting (`inpaint.rs`), procedural high-DPI `tiny-skia` studio mockups (`phone-portrait`, `tablet-landscape`, `browser-window`, `desktop-laptop`) with bounded preview + cancellable async export + `stitch-cli mockup`, upgraded Rust alignment/grouping/floating/seam DP + deadlock-free read-locked bridge, Android `MediaProjectionForegroundService` (non-recursive stop, aspect-preserving dims, 6-permission allowlist, `run_host_gate.sh both` PASS), Linux Wayland ScreenCast + PipeWire GStreamer and X11/Windows graceful `'q\n'` live capture, Firefox 161 W3C WebDriver BiDi (`web_capture_bidi.dart`) + Chromium CDP web capture (real Firefox loopback + deterministic CDP WS suites passing), real `/usr/bin/tesseract` OCR language discovery + TSV suite passing, SSRF/redirect-hardened runtime HTTPS + session-only bearer-token Cloud Sync and Plugin Catalog (`listInstalled`/`uninstall`), `apps/stitcher/ios/` Runner + `stitcher_ios` Photos/HEIC-transcode/storage/index/share adapter (`test_ios_target.py` + `stitcher_ios_test.dart`), OpenCV reference harness, and all 9 targeted LCOV reports (`validate_coverage.py`) are implemented and locally verified. External items still requiring non-Linux hardware, external accounts, or a local Chromium install: physical Android API 34 live-capture/profiling/HDR, native Windows/macOS/iOS execution, a Chromium binary to execute the skipped real Chromium CDP loopback test, clearing GitHub Actions `owner invocation blocked` + repo admin protection, hosted CI/release signing/attestation, and store publication. |

## 22. Current Release Contract

The first public release target is Android, Windows, and Linux with manual
import, recent-screenshot discovery where the platform capability exists,
smart vertical and plain composition, manual seam correction, crop/reorder,
annotations and redaction, PNG/JPEG export, PDF and sliced export when their
release gates pass, desktop drag-and-drop, Android share-intent input, editable
saved projects, and offline processing without an account, ads, telemetry, or
watermark.

Recording import is part of the target only on platforms whose backend
requirement is satisfied. It is not a claim that FFmpeg is bundled. A release
candidate is not complete merely because a feature exists in source; the
corresponding test, fixture, adapter, packaging, and privacy evidence must
also pass.

## 23. Expanded Capability Contract and Explicit Gaps

The following are binding product targets. They must not be removed from the
implementation checklist because an earlier draft called them deferred:

* live capture through MediaProjection, Windows Graphics Capture, or PipeWire;
* bounded web-page capture;
* a device mockup library with checked-in assets and screen bounds;
* OCR-driven content tools with typed executable/device unavailability;
* file-oriented cloud synchronization with integrity checks and recovery;
* a permissioned plugin catalog and verified installation path;
* deterministic generative removal or inpainting in the Rust renderer;
* iOS Photos intake through a platform adapter;
* an optional OpenCV research harness kept out of production builds;
* WebP/AVIF/HEIF policy and implementation decisions with real codec tests.

The current codec boundary is explicit: the shared Rust path decodes PNG,
JPEG, and WebP (including EXIF orientation/capture time and ICC profiles) into
normalized RGBA working pixels and exports PNG, JPEG, lossless WebP (up to
16,383 px per axis), PDF, and sliced PNG; AVIF has bounded ISO-BMFF
`ftyp`/`ispe`/`pitm`/`irot` probing and deterministic fixture coverage but
returns `avif_decoder_unavailable` until a native AV1 decoder is wired;
HEIF/HEIC returns `heif_decoder_unavailable` from its container signature path.
Android and iOS adapters transcode AVIF/HEIF into lossless PNG via
device-native decoders when available and report typed unavailability
(`image_decoder_unavailable` on Android) when absent. None of these paths
silently trusts a filename or relabels one codec as another.

Each target requires a shared platform or Rust implementation, a bounded
failure path, focused tests/fixtures, and a user-facing capability state. A
source-level placeholder, a catalog entry, or a native method-channel name is
not completion evidence.

Named evidence still needed before making stronger claims includes hosted
Windows end-to-end results, physical-device Android memory measurements, and
Android HDR decoder coverage on device families whose system codecs support
the recorded PQ/HLG inputs, native clean installation/upgrade receipts, a
network-restricted F-Droid build, Flathub namespace acceptance, AUR ownership,
and store submissions/reviews. The checked-in recording fixtures, package
contracts, local journeys, and bounded CDP loopback receipt are evidence, but
they do not substitute for those platform-owner or hosted gates.

The primary engineering principle is that every future platform should only
need to answer three questions: **how assets enter the project, how exports
leave it, and which native conveniences are available.** Everything between
those points remains the same Flutter product and Rust engine.
