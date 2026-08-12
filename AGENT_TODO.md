# Active Phase TODO — Phase 6.4 Recording and HDR Evidence

Objective: replace synthetic-only recording confidence with deterministic,
runnable SDR, PQ, and HLG fixture evidence that crosses the real desktop media
adapter and shared Rust selector, while pinning timestamps, selected frames,
direction boundaries, quota, cancellation, and cleanup. Android system-decoder
evidence should use the same fixture where the API 34 emulator can decode it.

## Baseline and fixture contract

- [ ] Inventory `packages/stitcher_desktop/lib/video_import.dart`, Android
      `VideoFrameExtractor`, the FRB video-selection operation, existing Dart/
      Kotlin/Rust tests, and available local `ffmpeg`/`ffprobe` capabilities.
- [ ] Define the smallest reproducible SDR/PQ/HLG recordings and a checked-in
      manifest with generator command/tool versions, hashes, dimensions,
      duration, expected staged timestamps, selected frames, segments,
      direction changes, and tone-mapped pixel probes.
- [ ] Decide whether generated video binaries are committed or deterministically
      generated in the test gate; do not add a fixture with no runnable oracle.
- [ ] Keep live capture out of scope and preserve the platform contract:
      Android uses its system decoder; desktop uses discovered external
      `ffmpeg`/`ffprobe`; full-resolution pixels never cross FRB.

## Test-first implementation

- [ ] Add failing focused tests for real desktop SDR staging and Rust keyframe
      selection before changing production behavior.
- [ ] Add real PQ and HLG staging tests that verify 16-bit PNG/cICP metadata and
      trusted tone-mapped sRGB probes, not merely ffprobe labels or command-line
      arguments.
- [ ] Pin strictly increasing sampled timestamps, near-duplicate removal,
      selected keyframes, pause/direction boundaries, and deterministic segment
      choice through the shared Rust selector.
- [ ] Prove byte quota failure and cooperative cancellation clean every partial
      staging directory and terminate/drain the external process.
- [ ] Prove successful handoff cleanup and failure cleanup without deleting the
      original recording or escaping the app-owned temporary root.
- [ ] Add API 34 system-decoder coverage for the fixture if supported by the
      pinned emulator; document any codec/HDR limitation as an explicit
      platform evidence gap rather than substituting a mock.

## Verification and closeout

- [ ] Run fixture-manifest/generator checks, focused Rust video tests, desktop
      adapter tests, Android adapter/Kotlin tests, and relevant real-engine
      product journey(s).
- [ ] Run Flutter analyzer and affected app tests; run broader Rust/Flutter gates
      when production code or shared contracts change.
- [ ] Update `fixtures/README.md`, PLAN Phase 6.4 evidence, execution reference,
      changelog, complaints, privacy/method-channel docs if behavior changed,
      and `RELEASE_EVIDENCE.md` only for evidence that actually ran.
- [ ] Inspect and stop repo-owned ffmpeg/Cargo/Rust/Flutter/Dart/Gradle/emulator
      processes; preserve unrelated user Chromium sessions.
- [ ] Commit Phase 6.4, then replace this file with the Phase 6.5 annotation-
      golden checklist.

## Handoff state

Phase 6.3 is committed at `d3f47e5`. Local evidence passed there: Flutter
analysis, 15 Android adapter tests, Kotlin host tests/lint, the API 34 denial
journey, and the full API 34 MediaStore/project/export/reopen/share journey.
Two later attempts to rerun the legacy initialization smoke timed out during
expensive three-ABI builds before any test ran; they were not assertion
failures. No recording or HDR video fixture exists yet. Hosted Windows/final-SHA
quality evidence, signed release artifacts, and physical-device memory evidence
remain open external gaps.
