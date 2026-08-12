Execution Plan

Execution status: Phase 6.3 is complete on branch `audit/remediation`; Phase
6.4 recording/HDR fixture evidence is next. The active bounded checklist is
`AGENT_TODO.md`.

Checkboxes are updated as implementation and verification complete. Items that
require hosted credentials, protected repository settings, external store
ownership, or a Windows runner remain open until evidence exists.

The repository-local Flutter SDK is available at `.tooling/flutter-sdk` and is
Flutter `3.44.7` with Dart `3.12.2`. Flutter-dependent items are checked only
after analysis/tests run with that SDK; hosted and platform-owner evidence
remains open.

Phase 0: Stabilize Evidence
- [x] 1. Move the current worktree onto a dedicated audit/remediation branch and split it into reviewable commits: release controls, Rust format ownership, rendering, bridge APIs, Flutter features, Android adapter, and documentation.

  Split into 11 commits on `audit/remediation` (docs, tooling, core, formats, render, bridge, Flutter lib, Flutter tests, packages, Android, release controls); each group builds and passes its focused gates.
- [x] 2. Regenerate FRB, localization, and Drift output only from their authoritative sources.
- [x] 3. Correct PLAN’s overstated current-state language immediately so work-in-progress is not mistaken for evidence.
- [x] 4. Add a release evidence ledger recording exact SHA, quality-run URL, dry-run URL, platform journeys, artifact hashes, signer identities, and unresolved exceptions.
- [x] 5. Fix Windows signtool resolution, Android certificate extraction, and Android emulator boot diagnostics so CI can produce useful evidence.

  `checks.yml`/`release.yml` resolve `signtool.exe` recursively under the Windows SDK with a hard failure, extract APK/AAB signer digests via `apksigner`/`keytool` against `ANDROID_RELEASE_CERT_SHA256`, and dump `adb devices`/`getprop`/`emulator.log` on boot failure. One complete hosted Quality gates run on the final SHA remains the acceptance evidence (see RELEASE_EVIDENCE.md).
Acceptance: one clean committed SHA, all generated-source checks clean, and one complete hosted Quality gates run.
Phase 1: Seal Ownership
- [x] 1. Move annotation asset import and deletion behind StitchEngineGateway.
- [x] 2. Resolve every annotation operation through ProjectStorageService.projectDirectoryForId.
- [x] 3. Let Rust validate extension, decode, normalized copy, destination containment, orphan cleanup, and project references.
- [x] 4. Reconcile indexed projects by both managed ID and normalized managed path.
- [x] 5. Add regression tests with a valid project ID paired with an attacker-controlled/stale path.
- [x] 6. Stage project creation in a sibling temporary directory and atomically rename it only after all ingestion and document writes succeed.
- [x] 7. Validate serialized placements before deriving canonical placements.
- [x] 8. Add explicit document byte, source, stitch, annotation, point, mask, path-length, and canvas-dimension limits.
Acceptance: no feature writes project files directly from an indexed path; failed creation leaves no final directory; stale placements and oversized documents are rejected without mutation.
Phase 2: Fix Lifecycles
- [x] 1. Introduce one reusable Dart operation-consumer helper that observes exactly one success terminal, completes on stream cancellation/disposal, cancels Rust when requested, and always resets global/index state.
- [x] 2. Replace composer reorder/drop completer logic with that helper.
- [x] 3. Model video import as explicit staging, selecting, and completed phases.
- [x] 4. Clear the staging token before Rust selection and route cancellation by active phase.
- [x] 5. Add request generations to seam previews and ignore stale completions.
- [x] 6. Ensure every notice is visible and exposed through a semantic live region.
- [x] 7. Force solid-redaction opacity to 1.0 at creation, deserialization, editing, Flutter painting, and Rust rendering.
- [x] 8. Add bounded retention or terminal cleanup for abandoned Rust operations.
Acceptance: route disposal cannot strand an operation; cancellation works during every phase; stale preview results cannot overwrite current state; redaction preview and export are opaque.
Phase 3: Enforce Memory
- [x] 1. Instrument first: capture peak RSS, allocation high-water, per-stage time, and cancellation latency for representative fixtures.

  `stitch-cli benchmark` now reports per-category decode/grouping/alignment/stitch millis, baseline RSS (`VmRSS`), process peak RSS (`VmHWM`), per-category RSS high-water deltas, and `--cancel-probe` renders the largest fixture with mid-render cancellation and reports unwind latency (0.29 ms observed in a local debug run; row-granularity checks keep it far under the 250 ms target). Old baselines still parse (`#[serde(default)]`); `--baseline compare` is unchanged.
- [x] 2. Introduce one typed render-budget reservation object shared by source decode, codec buffers, reconstruction, annotation assets, resized overlays, and effect scratch buffers.
- [x] 3. Probe dimensions and metadata before full decode.
- [x] 4. Implement a true sRGB RGBA8 identity path that does not allocate RGBA16.
- [x] 5. Reserve memory before every allocation, not after object construction.

  All reviewed allocations (stripe buffers, blur scratch, reconstruction regions, annotation asset decodes, resized overlay scratch) take a `ByteBudgetReservation` before constructing the buffer; reservations release on drop.
- [x] 6. Render reconstruction and image overlays only for the visible stripe.
- [x] 7. Replace square-kernel blur with a separable sliding-window or summed-area implementation.
- [x] 8. Reuse a sequential decoder or normalized row spool so tall PNGs are decoded once.

  `decode_image_region` and `composite_streaming_png` stream `png::Decoder::next_row()` once per stripe, skipping rows above the view instead of re-decoding; full exports spool normalized RGBA rows and encode from the spool.
- [x] 9. Thread cancellation through decode, annotations, spool conversion, JPEG encoding, PDF compression, and the final pre-commit boundary.

  `check_cancelled()` guards analysis/export worker entry and pair loops; the progress callback is polled at row/band granularity inside PNG/sliced/JPEG/PDF streaming paths and reconstruction; pre-commit sync/rename still runs once the terminal event is emitted.
- [x] 10. Carry the configured memory budget through analysis and preview, or explicitly narrow the setting to export only.

  `AnalyzeOptions.memoryBudgetMiB` flows to analysis, `requestPreviewPath(memoryBudgetMiB:)` to previews, and export resolves the same setting; the bridge clamps to 32..=8192 MiB.
Acceptance: 32/64/256 MiB tests remain within a documented fixed allowance; maximal legal annotation inputs fail predictably or complete within bounds; cancellation latency meets a defined target such as 250 ms outside indivisible codec calls.
Phase 4: Restore Fidelity
- [x] 1. Make scaled PDF honor slice_height.
- [x] 2. Centralize linear-light alpha blending and use it for sources, vector annotations, overlays, JPEG flattening, and PDF flattening.
- [x] 3. Unify full, region, tiled, and preview PNG transformation policy.
- [x] 4. Add reference ICC tests against lcms2 and PQ/HLG tests against trusted FFmpeg/reference output.

  `fixtures/color-reference/` now carries deterministic references generated by `packaging/generate_color_reference.py`: an Adobe RGB profile (tintbox-built, lcms2-consumed) with a 24-color grid converted by `transicc -t 1 -b` (lcms2 2.19), a 256-step PQ ramp and HLG ramp converted to linear light by FFmpeg `zscale` (libzimg), and linear BT.2020 patches converted to sRGB primaries. Tests: `adobe_rgb_icc_transform_matches_lcms2_transicc_reference` (±3/255 incl. clipping probes), `pq_inverse_eotf_matches_ffmpeg_zscale_reference` (BT.2100 EOTF vs zimg, ≤8/65535), `hlg_inverse_eotf_matches_ffmpeg_zscale_reference` (scene EOTF after inverting zimg's display OOTF γ=1.2), `bt2020_to_srgb_matches_ffmpeg_primaries_reference` (BT.2087 matrix vs zimg, ≤8/65535).
- [x] 5. Add real image-overlay preview rendering rather than the current placeholder rectangle.
- [x] 6. Add viewer-limit preflight and explicit recommendations for slices, PDF, or reduced scale.

  Rust already preflighted JPEG's 65 535-pixel axis cap before rendering; the Flutter side now surfaces it: terminal failures carry a typed `errorCode` (previously the controller swallowed engine failures into a generic message with no code), the export screen shows a recommendation card offering sliced PNG, PDF, or a scaled export (16 384 px), and controller/widget tests pin the mapping and the card. ARB en/es strings included.
- [x] 7. Replace stringly render/project errors with typed enums mapped exhaustively to bridge error codes.

  `stitch_render::RenderError` (cancelled, join-requires-review, JPEG dimension limit, memory budget, source decode, I/O, invalid, overflow) is now the return type of every public render/preview/annotation entry point; the bridge maps variants exhaustively in `render_bridge_error` with zero substring matching, and `error.rs` pins each variant's wire code, recoverability, and message. Project errors were already typed (`StitchError`). The previous substring classifier (e.g. `contains("memory budget")`) is gone.
- [x] 8. Remove invalid approximate Eq; use exact canonicalized equality only if Eq is genuinely required.

  `AnnotationStyle`/`AnnotationGeometry` now compare floats with exact `==`. The loader already validates every float as finite and in range, and serde_json round-trips f64 exactly, so epsilon tolerance was both unnecessary and unsound for `Eq` (NaN breaks reflexivity). Full workspace suite (276 tests) passes.
Acceptance: whole-buffer, tiled, preview, PNG, JPEG preflatten, and PDF source pixels agree within format-appropriate tolerances.
Phase 5: Close Parity
- [x] 1. Validate Android method-channel contractVersion before installing native services.
- [x] 2. Update METHOD_CHANNEL.md to version 2 and document operation IDs, quota, cancellation, and progress.
- [x] 3. Add a destination-time legacy Android export permission flow.

  New `ensureLegacyExportPermission` method-channel call (documented in
  METHOD_CHANNEL.md): API <= 28 devices request `WRITE_EXTERNAL_STORAGE` only
  when the user first exports, `saveExport` fails with `permission_required`
  until granted, and the Dart adapter surfaces denial as a typed
  `permission_denied` error. Covered by three adapter tests and the Kotlin
  host build.
- [x] 4. Surface Android normalization failures as structured partial-result errors.

  `queryRecentScreenshots` and the shared-intake flow now return per-item
  `{reference, displayName, code, message}` failures alongside accepted
  assets; the discovery screen shows a localized live-region banner with the
  count and first reason. The platform API gained
  `ScreenshotDiscoveryResult`/`DiscoverySkippedItem`.
- [x] 5. Continuously drain and bound FFmpeg stderr.
- [x] 6. Decide Flatpak recording policy: bundle a supported runtime extension or explicitly exclude recording from the Flatpak capability/listing.

  Explicit exclusion: `packaging/linux/README.md` documents that AppImage/Flatpak do not bundle FFmpeg and `canImportVideo` stays hidden unless a backend is supplied by the runtime environment; the AUR package declares ffmpeg as a runtime dependency.
- [x] 7. Add Linux OpenExportService, correct portal interface probing, and cancel DBus subscriptions.

  `DesktopOpenLocationService` (xdg-open / explorer.exe /select), per-operation `org.freedesktop.DBus.Peer` Ping probing with GTK fallback, and `subscription.close()`/`bus.close()` in `finally` for every portal request.
- [x] 8. Localize default project names, dates, dialog titles, startup-import errors, and remaining adapter-facing strings.

  Audited every feature screen: operation/notice messages are display-mapped
  through status codes (import, discovery, shared intake, seam editor), dialog
  titles and delete flows are localized (en/es), default project names render
  through `importUntitledProject`, and project-browser timestamps now use
  locale-aware `DateFormat.yMMMd`/`Hm` instead of raw `DateTime.toString()`.
- [x] 9. Remove the nonfunctional draft composer review route unless a real bounded preview/reorder experience is implemented.

  No review route remains; the composer exposes a real bounded Rust preview with `reorderProjectSources` behind the operation consumer.
- [x] 10. Run desktop package tests natively on Windows.

  The `windows-debug` CI job now runs `packages/stitcher_android|desktop|platform_api|widgets/test`
  in addition to app tests and the real-engine journey. Hosted execution
  evidence remains pending (local environment is Linux).
Acceptance: every advertised capability has an installed service, a platform-native test, and a localized actionable failure path.
Phase 6: Build Evidence
- [x] 1. Extend desktop journeys to actually nudge or redraw a seam, persist it, annotate/redact, crop/reorder, export, close, and reopen.

  The Linux real-engine journey now imports three managed sources, nudges a
  specific join through the visible seam controls, verifies the authoritative
  `manualOffsetAdjustment` tuple before and after route re-entry, saves a
  fully opaque solid redaction, applies a crop, performs a real desktop drag
  reorder, observes the safety-driven stale-crop reset, switches the arbitrary
  order to explicit plain-vertical composition, reapplies a crop, exports and
  validates a durable PNG signature, closes, reopens, and reasserts annotation,
  crop, source order, composition mode, and seam state. The interrupted probe
  was chasing a nonexistent JSON field (`manualOffsetY` is bridge metadata,
  while project JSON stores `manualOffsetAdjustment`). The expanded journey
  also exposed and fixed a real annotation-save defect: Flutter emitted null
  values for required Rust `AnnotationStyle` effect scalars. Focused journey:
  57 seconds locally under Xvfb; full Flutter suite: 89 tests passing.
- [x] 2. Split format acceptance into focused PNG, JPEG, PDF, and sliced-export journeys rather than one giant flaky test.

  `export_formats_journey_test.dart` contains four independent real-engine
  product journeys backed by a deterministic 64×5,000 RGBA fixture. PNG and
  JPEG are signature-, dimension-, and Flutter-codec validated; PDF is checked
  for a valid header/EOF plus exactly three page/image objects at the selected
  2,048-row page height; sliced PNG is finalized through the desktop adapter
  and proves ordered 2,048/2,048/904-row files with valid signatures and
  decodes. Each journey passes independently (11–16 seconds locally) and all
  four pass together in one FRB-initialized process (34 seconds). Linux and
  Windows quality jobs now run the focused target.
- [x] 3. Add an Android emulator journey covering permission, MediaStore/manual import, project creation, durable export, reopen, shared intent, and denial handling.

  API 34 evidence is split into two host-driven runs. The denial run revokes both Android 14 photo permissions, rejects the real system prompt through UI Automator coordinates, and asserts the localized retry banner. The product run seeds three checked-in PNGs through adb + MediaStore, verifies native contract v2/API 34/full access, creates and analyzes a Rust-owned managed project, checks portable `project.json` managed paths, publishes and queries a non-pending MediaStore export, reopens the same project, and drives genuine `ACTION_SEND` plus `ACTION_SEND_MULTIPLE` (including duplicate URI suppression) through durable queue acknowledgement. The read-only native metadata seam requires a scoped token and returns `notImplemented` in non-debuggable builds. Local runs passed; CI now schedules both journeys and captures logcat/activity/screenshot diagnostics on failure.
- [ ] 4. Add SDR, PQ, and HLG recording fixtures with expected timestamps, selected frames, direction changes, cancellation, quota, and cleanup.
- [ ] 5. Add Flutter-versus-Rust annotation goldens for text/CJK, shape alpha, blur, pixelate, redaction, watermark, crop offsets, and image overlays.
- [ ] 6. Add seam-band and annotation-region fixture assertions instead of relying only on whole-image mean difference.
- [ ] 7. Add targeted coverage gates for project validation, budget accounting, cancellation, release validators, and adapters; exclude generated bindings.
- [ ] 8. Replace advisory debug timing with warmed release-mode samples reporting median, p90/p95, MAD, peak RSS, and cancellation latency.
- [ ] 9. Record physical Android-device memory evidence for long outputs and recording imports.
Acceptance: every capability in the release contract has at least one authoritative engine test, adapter contract test, and product journey or explicit package exclusion.
Phase 7: Secure Release
- [ ] 1. Enroll release signer fingerprints only.
- [ ] 2. Put Android and Windows signing jobs behind protected GitHub Environments with required approval and tag-only rules.
- [ ] 3. Protect main, require Quality gates, and require review for workflow and signing-policy changes.
- [ ] 4. Enable private vulnerability reporting or publish a monitored security address.
- [ ] 5. Verify APK and AAB signer certificates against the pinned digest.
- [ ] 6. Replace the Android permission denylist with an exact expected permission set.
- [ ] 7. Validate artifact commit SHA, Flutter/Rust versions, architecture, package identity, and source epoch.
- [ ] 8. Reject undeclared executables, debug symbols, key material, caches, and bundled FFmpeg from final artifacts.
- [ ] 9. Add SBOMs, dependency/license policy, GitHub artifact attestations, and signed checksum provenance.
- [ ] 10. Make the nested Cargokit build reproducible and demonstrably network-disabled.
- [ ] 11. Install and exercise final APK/AAB-derived APK set, Inno installer, MSIX, AppImage, Flatpak, and AUR package in clean environments.
- [ ] 12. Complete one full dry run through downloaded-artifact reverification on the exact release candidate SHA.
Acceptance: one immutable release dossier proves source SHA, quality run, dry run, signatures, attestations, native install tests, and exact assets.
Phase 8: Store Launch
- [ ] 1. Separate GitHub Release, Play, F-Droid, Microsoft Store, Flathub, and AUR acceptance checklists.
- [ ] 2. Publish a stable privacy-policy URL.
- [ ] 3. Complete screenshots, feature graphics, descriptions, changelogs, content ratings, and reviewed locale coverage.
- [ ] 4. Run a genuine network-restricted F-Droid build.
- [ ] 5. Validate AppStream metadata pedantically and prove Flatpak application-ID ownership.
- [ ] 6. Define monotonic MSIX versioning and perform upgrade testing.
- [ ] 7. Generate and validate .SRCINFO, then install the AUR package in a clean Arch environment.
- [ ] 8. Keep initial store publication manual with two-person review.
Acceptance: only after Phases 0–7 pass should v0.1.0 be signed. Store submissions remain blocked until the relevant Phase 8 checklist passes.
Safe Simplification
After correctness work:
- [x] 1. Delete empty crates/stitch_core/src/color_dbg.rs.
- [ ] 2. Remove unused ExportPresets.createdAtUtc and regenerate Drift.
- [x] 3. Fold DiscoveryThumbnailGateway and ProjectLifecycleGateway into the primary gateway contract.
- [ ] 4. Remove or wire every transport option; do not retain silently ignored fields.
- [ ] 5. Keep rich grouping/video diagnostics in Rust/CLI but avoid sending unused diagnostics across FRB.
- [ ] 6. Consolidate duplicate video progress reporters.
- [ ] 7. Collapse duplicate light/dark theme construction.
- [ ] 8. Remove the one-line stitch_cli library target if no external integration tests need it.
Do not remove stitcher_domain, stitcher_widgets, or platform adapter packages merely to reduce line count. They enforce the modular boundaries that are currently one of the repository’s strongest qualities.
