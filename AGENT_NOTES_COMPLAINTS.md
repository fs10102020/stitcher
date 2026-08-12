# Agent Notes & Complaints

Working ledger for the audit/remediation push. Updated per phase. Harsh, honest,
useful. Ordered roughly newest-last.

## Phase 0 observations

- The previous session left the ENTIRE audit as uncommitted working-tree changes
  (103 files). One bad `git reset --hard` would have vaporized weeks of work.
  Committing incrementally should have happened first, not last. Lesson: branch
  hygiene is part of the deliverable, not a nicety.
- `CURRENT_EXECUTION_PLAN_REFERENCE.md` had nine items whose implementation
  existed in the tree but whose checkboxes were never flipped (P3.4/3.5/3.8/3.9/
  3.10, P4.3, P5.6/5.7/5.9). Either the checkboxes are maintained by hand at the
  end (fragile), or nobody re-read the plan against the code. A generated
  "plan vs. code" verification would be better, but plan items are prose — so at
  minimum, flip checkboxes in the same commit as the implementation.
- Historical Phase 0 finding (fixed in Phase 4): `render_bridge_error` mapped
  render failures by SUBSTRING matching (`message.starts_with(
  "joinRequiresReview:")`, `message.contains("memory budget")`). A render error
  containing “memory” but unrelated to budget could be misclassified; typed
  `RenderError` variants now map exhaustively.
- Historical Phase 0 finding (fixed in Phase 4):
  `AnnotationStyle`/`AnnotationGeometry` used `f64::EPSILON` equality while
  claiming `Eq`; NaN broke reflexivity. They now use exact canonicalized
  equality after strict finite/range validation.
- The CI workflows were clearly patched many times (commit subjects like
  "temp: env round-trip probe", "temp: cert round-trip diagnostic", "temp:
  7zip layout diagnostic"). Those probe commits are noise in history; the
  workflow files have grown long. Consider splitting into `windows-signing.yml`
  include or a composite action. Not doing it now — risk/benefit is bad.
- Historical Phase 0 finding (fixed in Phase 6.3): `METHOD_CHANNEL.md`
  documented `extractVideoFrames` WITHOUT the `operationId` and `byteQuota`
  arguments that the Kotlin host required, and omitted
  `cancelVideoFrameExtraction` plus `videoImportProgress`. The doc had been
  bumped to v2 while already drifting from code. Docs that lag code are worse
  than no docs.
- The `HomeShell` discovery auto-select logic (`hasConfidentDiscovery` +
  `_destinationSelectedByUser`) is the kind of heuristic UX that will annoy
  power users; there is no test pinning the auto-select behavior. If the user
  navigates away, the flag sticks for the session — acceptable, but untested.
- `git log` shows the branch is full of "temp:" diagnostic commits; those
  should have been squashed before this audit branch was shared. History
  hygiene matters for a release audit trail.

## Codebase complaints (general; preserve historical context)

- Fixed in Phase 4: `stitch_render` returned `Result<_, String>` in most places,
  and error strings drove bridge control flow. Stringly errors made exhaustive
  matching impossible at the FFI boundary; the crate now uses typed
  `RenderError` variants.
- Duplicate `_VideoImportProgressReporter` classes exist in both
  `stitcher_android` and `stitcher_desktop` with subtly different semantics
  (Android tracks total frames as nullable, desktop clamps differently). This
  is exactly the drift the modular boundaries were meant to prevent. The
  reporter belongs in one shared package.
- `ExportPresets.createdAtUtc` is written on every insert and never read by
  anything. Dead column kept alive by "schema stability" fear; the Drift DB is
  disposable by design, so removing it is free.
- Theme construction duplicates ~40 lines between light/dark with only
  brightness/seed differing; when a theme property changes it has to be edited
  twice. Collapse into a shared builder.
- The `stitch_cli` package has a `lib.rs` whose only consumer is its own
  `main.rs`. It exists "for integration tests" that don't exist. Delete it.
- `pairEvidence`/`rejectedAlternatives` cross FRB into Dart but the only
  consumer is a gateway-side sanity assertion. If the assertion is valuable it
  should live in Rust; if it's not, the payloads should not cross the bridge.
- Fixed in Phase 5: the Android adapter had no destination-time legacy
  write-permission path for API <= 28 even though `saveExport` needed it.
  `ensureLegacyExportPermission` now requests the manifest-capped permission
  only when export requires it.
- Fixed in Phase 5: Android discovery normalization failures were silently
  skipped. Discovery/shared intake now return structured per-item failures and
  the UI surfaces a localized partial-result notice.
- Historical Phase 0 finding (fixed in Phase 6.1): the desktop journey did not
  nudge a seam, annotate, crop, or reorder — it merely opened the seam editor
  and exported. It was a smoke test wearing a journey's clothes.
- No recording fixtures exist anywhere; the video pipeline (staging quotas,
  keyframe selection, direction changes) is exercised only through synthetic
  unit data. FFmpeg is installed in this environment — there is no excuse.

## Phase 3-4 progress notes

- The render crate was ~1 800 lines of `Result<_, String>` with the BRIDGE
  substring-matching error messages ("memory budget", "jpegDimensionLimit:")
  to decide wire codes. A render error containing the word "memory" that was
  NOT a budget error would be misclassified. Now `RenderError` is typed end to
  end and the bridge match is exhaustive. This was the highest-value cleanup
  so far; it also caught two pre-existing soft spots: `image.take_error()`
  returned a raw String into the error path, and the PDF spool closure leaked
  `FormatError` across the boundary.
- Converting error types mechanically via regex + compiler iteration worked
  well; the compiler caught every missed site. But the regex pass also
  introduced two classes of bugs: dropping `Err()` wrappers and missing
  closing parens. Lesson: for bulk mechanical refactors, prefer a script that
  emits + recompiles per file, or do it in smaller per-function chunks.
- zimg (via FFmpeg zscale) DOES implement the PQ EOTF but normalizes PQ to a
  100-nit peak and applies the HLG display OOTF (gamma 1.2) — both must be
  inverted in the reference tests. zimg's `transferin=`/`primariesin=` options
  refuse HDR transfers ("no path between colorspaces"); `setparams` before
  `zscale` is the only reliable way to attach input properties. Documented in
  packaging/generate_color_reference.py.
- transicc reports raw unclipped values (negative / >255) for out-of-gamut
  colors — the fixture generator stores them and the test asserts both
  implementations clip identically. Our tintbox path clips exactly like lcms2;
  worst delta over 24 colors was 3/255.
- The `lcms2` Rust crate is NOT usable in this environment: `lcms2-sys` is
  absent from the offline registry cache. System `transicc` (lcms2 2.19) is
  the independent reference instead, which is arguably better (real LittleCMS
  in production use).
- Flutter export UI: the controller previously swallowed engine terminal
  failures into a generic message with NO errorCode — the banner never showed
  engine-side messages at all (the user only saw the operation status line).
  Now terminal failures populate errorMessage + errorCode, and the JPEG
  dimension preflight/recommendation card is driven by both the descriptor
  and the failure code.

## Phase 5 completion notes

- Destination-time legacy export permission (API <= 28 WRITE_EXTERNAL_STORAGE)
  implemented end to end: Kotlin `ensureLegacyExportPermission` (+ dedicated
  request code and preference so it never collides with the photo-access
  flow), `saveExport` fails with `permission_required` until granted, Dart
  adapter surfaces denial as typed `permission_denied`. Three adapter tests.
  At Phase 5 closeout, the METHOD_CHANNEL.md row for `extractVideoFrames` still
  did not document `operationId`/`byteQuota` or
  `cancelVideoFrameExtraction`; Phase 6.3 later corrected that debt.
- Structured normalization partial results: `queryRecentScreenshots` and
  shared-intake now return per-item `{reference, displayName, code, message}`
  failures; the discovery screen renders a localized live-region banner.
  `MediaDiscoveryService` now returns `ScreenshotDiscoveryResult` — the
  interface change rippled through two test fakes and the desktop adapter;
  fine, but note the Android discovery flow silently returned an empty list
  before — failures were INVISIBLE to users. This was a genuine UX bug.
- Localization audit: feature screens are display-localized via status-code
  mapping (the hardcoded `message:` literals are code-level fallbacks, not
  user text). Real gap found and fixed: project-browser timestamps used raw
  `DateTime.toString().split('.')` — now locale-aware `DateFormat.yMMMd/Hm`.
- Windows CI now runs the desktop package tests natively (item 5.10). The
  hosted run remains the only missing evidence.

## Phase 6.1 debugging saga (historical, resolved below)

At this point in the investigation the extended journey was written (3 sources;
nudge/redact/crop/reorder/export/close/reopen with project.json persistence
assertions), but the seam-nudge step appeared not to persist. This was later
proved to be a bad JSON oracle, not a product defect. Findings in investigation
order:

1. `find.text('Offset: +0, +0 px')` fails on the FIRST open — the seam
   editor's controls are a lazy ListView in a 440px ConstrainedBox below the
   preview; the offset label sits below the fold and is never built.
2. `scrollUntilVisible` is NOT sufficient for tapping: it stops when the
   target is BUILT (cache extent), which can still be off-screen. Combine
   with `ensureVisible`.
3. The keyboard-shortcut nudge (arrow down) scrolled the ListView instead of
   nudging — focus wasn't in the editor's Shortcuts scope (or the scrollable
   won the key). Dropped in favor of the pad.
4. The pad button IS enabled (`onPressed != null`) and `tester.tap` lands
   without a hit-test warning, yet `manualOffsetY` never reaches project.json
   and no "Seam operation failed" banner text is found.
5. CRITICAL probe flaw: the banner check reads 0 because the lazy ListView
   DISPOSES the top-of-list banner when the list is scrolled to the bottom.
   The "no error" conclusion is invalid until we scroll back to the top after
   the tap.
6. Rust is exonerated: `crates/stitch_bridge` has a passing unit test that
   nudges an auto-seam join by (2,-1) with `seam_path: None` and asserts the
   document round-trips. `fit_seam_path_to_overlap` clamps rather than
   errors for a 1px change, so an invisible path-fitting failure is unlikely.
7. The direct-gateway probe (call `engine.updateSeam` from the test,
   bypassing the UI) was added but the run was cut off by a command timeout
   before it printed. That is the decisive experiment: UI-vs-bridge fault
   localization.

Historical next move (completed): the direct probe and banner check were rerun.
The direct update succeeded; the completion section below records the actual
fault in the test oracle.

## Integration-testing complaints

- The compact seam editor is a nightmare to drive: lazy ListView inside a
  440px box, no keys on the nudge pad, tooltip-only labels, and state that
  rebuilds the list at a different scroll offset after every save. Adding
  stable Keys to the nudge pad buttons and the offset label would have saved
  an hour. Worth a small follow-up.
- `_saveSeam`'s success path runs `loadProject` + `_adoptDescriptor` + full
  preview reload for a one-pixel nudge — heavy, and it resets the scroll
  position of the controls list. The "Selected-pair preview updated." notice
  shown after the nudge is consistent with the success path having run in
  Dart while Rust never persisted — which would point at the FRB call
  failing between Dart and Rust (the write-lock path in `project_access` is
  the first suspect if the direct probe also fails).
- The journey's 8-minute timeout is consumed mostly by debug-build Rust
  analysis (~90s per open) and by 90-second `_waitFor` timeouts on failure.
  Failure diagnosis would be faster with shorter default waits and more
  `debugPrint` breadcrumbs in the test.

## Phase 6.1 completion — what was actually broken

- The alleged seam persistence failure was a **bad test oracle**. Both the UI
  tap and direct gateway probe returned a successful `SeamUpdateResult` with
  the requested offset. The test then polled `project.json` for
  `manualOffsetY`, a field that does not and must not exist there. The portable
  schema stores the pair as `manualOffsetAdjustment: [x, y]`; `manualOffsetY`
  is only bounded bridge descriptor metadata. Nearly two hours of prior
  debugging were spent exonerating working code because nobody opened
  `stitch_core::types::Stitch` and compared the serialized schema first. This
  is exactly why tests should derive assertions from the authoritative model,
  not from similarly named DTO fields.
- The journey then found a **real shipping annotation bug**: Flutter serialized
  `AnnotationStyle.blurRadius` and `pixelateBlockSize` as null for every tool
  except blur/pixelate, while Rust's strict, no-default schema requires both
  numeric fields on every annotation. Real-engine annotation saves therefore
  failed for rectangles, text, highlights, redactions, and most other tools.
  Existing widget tests all used a fake gateway that merely captured JSON and
  never deserialized it, so they certified malformed payloads as correct. That
  test architecture was dangerously self-congratulatory: it tested that Dart
  could produce JSON, not that the product could save an annotation. A focused
  redaction contract test now pins the complete style object, and the real
  journey proves Rust accepts it.
- The integration test's initial crop used `TextFormField` finders although the
  product uses plain `TextField`; its reorder step searched for `03.png`, but
  the dialog intentionally displays numbered source descriptors and managed
  paths are content hashes. Those steps had never executed before the seam
  oracle failed. In other words, the WIP journey was not merely blocked at one
  point; most of its remaining selectors were speculative fiction.
- Flutter's compact UI is hostile to deterministic automation without keys:
  lazy seam controls unmount above-fold status, `scrollUntilVisible` stops at
  cache extent, route SnackBars physically intercept the next route's bottom
  toolbar, and `dragUntilVisible` can leave a button center exactly under the
  viewport edge. Stable keys were added to semantic controls, not implementation
  internals. Tests still need explicit `ensureVisible` and notification/route
  synchronization because Flutter's helpers overpromise what “visible” means.
- The source reorder did not expose an engine bug: core deliberately resets a
  crop after a real reorder because old document coordinates can select
  unrelated content. The first arbitrary order also correctly caused
  `joinRequiresReview` in smart mode. The journey now chooses explicit plain
  vertical composition instead of dishonestly overriding an unrelated seam,
  reapplies crop coordinates in the new layout, and proves that state through
  export/reopen. This is safer and also covers a PLAN parity capability that
  the old journey ignored.
- Export failure diagnosis was awful because the terminal operation/error had
  no stable key. The test originally waited 90 seconds for a success marker
  even when the provider had already failed. Export operation phase and error
  banners now have keys, and the journey fails immediately with the wire code
  and visible messages. Slow tests are tolerable; slow tests that hide an
  already-known failure are not.
- The full Flutter suite passes 89 tests but emits repeated Drift “database
  created multiple times” warnings with intimidating corruption language.
  They appear to be deliberate quarantine/reopen tests, but drowning a green
  suite in corruption warnings trains maintainers to ignore genuinely serious
  database diagnostics. Tests should close the first instance before reopening
  or narrowly suppress the warning where duplicate construction is the exact
  behavior under test.
- Final local evidence: Flutter 3.44.7 analyzer clean, annotation/seam/reorder
  focused tests clean, all 89 app tests clean, and the real Linux journey green
  under Xvfb in 57 seconds. No repo-owned Cargo/Rust/Flutter/Dart/Gradle/
  Chromium/FFmpeg process leaked afterward.

## Phase 6.2 — format acceptance

- The old journey checked one PNG path and implicitly treated that as evidence
  for four materially different formats. That was lazy release reasoning: JPEG
  has its own encoder and 65,535-axis limit, PDF has page slicing and image
  object structure, and sliced PNG has a directory commit/finalization contract.
  They now have separate product journeys and artifact oracles.
- The focused fixture is 64×5,000, not another tiny 160-row benchmark image.
  At a selected 2,048-row boundary it forces exactly three PDF pages and PNG
  slices (2,048 + 2,048 + 904), proving both full boundaries and the partial
  tail. The generator and SHA/dimension contract are committed; hand-editing a
  binary can no longer silently mutate this evidence.
- A first attempt to run all four tests together failed after the first case
  because `runStitcherApp` initialized FRB on every test. FRB correctly rejects
  double initialization: native runtime state is process-global. The final
  target calls `initializeRustBridge` once in `setUpAll` and injects a fresh
  `FrbStitchEngineGateway`/managed storage/service bundle per independent case.
  Pretending each test owns the process would have made the suite pass only
  under four separate CLI invocations and fail under normal grouped execution.
- `createDesktopPlatformServices` previously allowed overriding only the
  file-shaped destination, not the sliced destination. That asymmetry forced
  real sliced tests toward an interactive picker or ad-hoc bundle duplication.
  A narrow sliced-service injection point now permits the real desktop
  validator/finalizer with a deterministic picker while keeping production
  defaults unchanged.
- Export controls lacked keys, so choosing formats/page heights required
  English text and brittle dropdown internals. Semantic keys now identify the
  format selector/options, JPEG quality, max dimension, and page/slice height.
  This is testability that mirrors actual user concepts, not keys sprayed onto
  arbitrary layout widgets.
- Artifact checks are deliberately format-specific: PNG/JPEG signatures,
  dimensions, and Flutter codec decodes; PDF header/EOF and exact page/image
  object counts; sliced filename continuity, PNG signatures/decodes, per-slice
  dimensions, and total reconstructed height. A success icon alone is not an
  artifact acceptance test.
- CI previously ran only the editing journey. Linux and Windows quality jobs
  now run the focused format target as a separate step, so a PDF-only or
  sliced-only regression cannot hide behind a green PNG export.
- Local evidence: each case independently green (PNG 11s, JPEG 14s, PDF 16s,
  sliced PNG 15s), grouped target green in 34s, analyzer clean, 89 app tests
  green, 37 desktop adapter tests green, fixture/ruff checks green, and the
  Phase 6.1 journey remains green in 57s.

## Phase 6.3 — Android evidence and automation pain

- The old Android “integration test” proved only that FRB initialized and a
  NavigationBar appeared. It said nothing about the platform contract that is
  most likely to break: runtime permission UX, provider streams, managed-copy
  ownership, MediaStore publication, process-retained share queues, or real OS
  intents. Calling that Android parity evidence was generous to the point of
  dishonesty.
- `integration_test` cannot service live FlutterDriver finder commands: its I/O
  callback deliberately implements only the integration protocol and throws
  `UnimplementedError: waitFor is not implemented`. The product journey
  therefore has a dedicated app target using the real FlutterDriver extension;
  mixing an endless host-coordination test into `android_smoke_test.dart` also
  double-initialized FRB and was architecturally wrong.
- Android's `am start` supports one URI extra but has **no URI-array switch**.
  `--eua` does not exist; repeated `--eu` leaves one Parcelable, and string
  arrays fail Android 13+'s typed `getParcelableArrayListExtra`. A tiny
  host-built, temporary APK is required to emit a genuine
  `ParcelableArrayList<Uri>` plus ClipData. It has no product dependency, asks
  only for image read access, targets API 34, and is uninstalled after the run.
- FlutterDriver reports offsets in logical pixels while `adb shell input tap`
  requires physical pixels. The first shared-project click silently landed in
  the list because nobody multiplied by the emulator's 2.75 device-pixel
  ratio. Worse, FlutterDriver's frame-synchronized tap could wait forever on
  live animation/frame churn even though the button was visibly enabled. The
  target now returns only devicePixelRatio through its driver data handler and
  the host taps the semantic button center in physical pixels.
- Cancelling a shared-image importer correctly leaves its native item pending;
  the initial test expected cancellation to consume it and then claimed the
  multiple queue should contain only two items. That expectation contradicted
  the product's commit-after-durable-project contract. The final journey creates
  a durable one-image project and observes count 1→0, then sends a multiple
  intent containing URI B, URI C, and duplicate URI B, observes exactly two
  pending content hashes, and observes 2→0 only after Rust analysis succeeds.
- The local AVD was briefly “stuck on splash” because global experimental ANGLE
  settings had been poisoned by prior manual probing. Clearing those settings
  restored normal rendering; this was not an app or Impeller defect. However,
  repeated Android debug builds are brutally expensive in this 8 GiB machine:
  the emulator uses ~3 GiB RSS and Gradle configured itself for an absurd 8 GiB
  heap. Runs must stop Gradle between phases and kill the emulator promptly.
- The denial test uses the real API 34 permission controller, revokes both
  `READ_MEDIA_IMAGES` and selected-photo access, locates the localized deny
  control from a UI Automator dump, taps its bounds, and checks the product's
  localized retry banner. This is authoritative behavior, not a fake adapter
  throwing `permission_denied` on cue.
- The native evidence seam is intentionally boring: contract/API/access state,
  pending local-path count, and metadata for one validated MediaStore item URI.
  It returns no pixels, cannot mutate state, checks `FLAG_DEBUGGABLE`, and
  requires a scoped token. A release build gets `notImplemented`; do not let
  this grow into a second control API.
- Local evidence: analyzer clean; all 15 Android adapter tests green; Kotlin
  `testDebugUnitTest` green; Android lint green; API 34 denial journey green;
  full API 34 MediaStore/project/export/reopen/ACTION_SEND/ACTION_SEND_MULTIPLE
  journey green. Two later legacy-smoke invocations hit deliberately short
  host build timeouts before tests launched; the two authoritative targets
  built the same APK and passed, so this is recorded as tooling cost rather
  than disguised as a test failure.

## Phase 6.3 closeout documentation audit

- Phase 6.3 was committed, but three top-level documents still told maintainers
  that Android had only an initialization smoke and no import/export journey.
  That is not harmless wording drift: it hides expensive authoritative evidence
  and sends the next maintainer toward the wrong target. `README.md`,
  `CONTRIBUTING.md`, PLAN's status table, AGENTS verification instructions, and
  the release ledger now distinguish the two host-driven API 34 journeys from
  the retained diagnostic smoke.
- PLAN had drifted internally. Its later testing/milestone sections accurately
  described the full Android journey while its opening status table contradicted
  them; its repository tree listed nonexistent `android.yml`, `linux.yml`, and
  `windows.yml`; its representative seam API still used the deleted viewport
  shape; and its capability sketch duplicated `canOpenContainingFolder`.
  Binding plans must be audited end-to-end, not patched only near the active
  checkbox.
- AGENTS claimed CI compared the benchmark baseline at tolerance 0.15. Actual
  Quality gates run correctness with no timing baseline, while the manual,
  advisory workflow uses 0.50. The stale instruction could make someone treat
  a deliberately non-gating, noisy timing sample as release evidence.
- `CHANGELOG.md` had not recorded any Phase 6 journey work. The unreleased
  section now names desktop editing persistence, independent format artifacts,
  and Android permission/MediaStore/share evidence without claiming hosted or
  signed artifacts.
- No implementation changed during this closeout, so rerunning multi-hour
  engine/emulator suites would add cost but no new behavioral evidence. The
  handoff records the exact previously passing gates and keeps hosted Windows,
  final-SHA Quality gates, signed artifacts, recording/HDR fixtures, and
  physical-device memory evidence truthfully open.
