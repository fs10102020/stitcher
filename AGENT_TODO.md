# Active Phase TODO — Phase 6.3 Android Emulator Journey

Objective: replace the Android initialization-only smoke with authoritative API
34 evidence for native contract negotiation, permission denial, MediaStore
intake, managed project creation/analysis, durable export, reopen, and real
share-intent intake.

## Environment and contract discovery

- [x] Inventory the old smoke, Kotlin host, method-channel v2, API 34 image,
      manifest permissions, adapter wiring, and CI emulator startup.
- [x] Boot the pinned API 34 x86_64 emulator with explicit SDK/JDK paths and
      verify adb/MediaStore access.
- [x] Keep Rust authoritative; use adb/system intents plus one read-only,
      token-gated seam that is unavailable in non-debuggable builds.
- [x] Define concrete oracles for denial UI, portable project JSON, managed
      sources, durable MediaStore bytes, reopen identity, queue counts, and
      acknowledgement.

## Implementation

- [x] Keep the small initialization smoke independent and add a dedicated
      host-driven full-journey target.
- [x] Seed deterministic checked-in PNGs into real MediaStore and discover them
      through the visible Recent flow.
- [x] Create/analyze a real managed Android project and assert project JSON.
- [x] Publish export through MediaStore, query its non-pending row/bytes, and
      reopen the same project from Projects.
- [x] Deliver genuine `ACTION_SEND` and `ACTION_SEND_MULTIPLE`; prove single,
      duplicate-suppressed multiple, and post-analysis queue acknowledgement.
- [x] Revoke both API 34 photo permissions, deny the actual system prompt, and
      assert the actionable localized discovery error.
- [x] Add a tiny test-only intent sender because `am start` cannot encode a
      `ParcelableArrayList<Uri>`; build/install it only from the host journey.
- [x] Document the complete method-channel video contract and debug evidence
      seam.

## Verification and closeout

- [x] Flutter analyzer clean; Android adapter package tests pass (15).
- [x] Kotlin `testDebugUnitTest` and `lintDebug` pass with the repository JDK.
- [x] API 34 permission-denial journey passes locally.
- [x] API 34 full MediaStore/project/export/reopen/share journey passes locally.
- [x] CI runs both authoritative journeys and captures failure diagnostics.
- [x] Inspect and stop all repo-owned emulator/Gradle/Flutter/Dart/Rust jobs.
- [x] Update PLAN, execution reference, method-channel docs, and harsh notes.
- [ ] Commit Phase 6.3, then replace this file for Phase 6.4.

Note: a separate local rerun of the legacy initialization smoke exhausted two
short command timeouts while rebuilding three Android ABIs; it did not reach a
test failure. The full and denial targets each built the same APK and passed.
