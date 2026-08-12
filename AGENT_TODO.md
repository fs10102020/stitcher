# Active Phase TODO — Phase 6.1 Desktop Product Journey

Objective: finish one authoritative Linux real-engine journey proving import,
analysis, seam persistence, opaque redaction, crop, reorder, durable export, and
reopen. This file intentionally contains only the current phase; it is cleared
and replaced at each phase boundary.

## Root-cause investigation

- [x] Reproduce the seam-nudge failure with the existing direct-gateway probe
      under a generous command timeout and retain the complete diagnostic log.
- [x] Localize the fault to UI dispatch, gateway/FRB, or persistence by comparing
      the UI tap result, direct `StitchEngineGateway.updateSeam` result, and
      `project.json` after each boundary.
- [x] If the UI path fails, scroll the lazy controls list back to its top and
      inspect the localized error/live-region banner before changing code.
      (Not needed: both calls succeeded; the JSON oracle was wrong.)
- [x] State and verify one root-cause hypothesis with the smallest possible
      test change; do not patch symptoms.

## Journey stabilization

- [x] Add stable widget keys only where needed for deterministic interaction.
- [x] Remove every `JOURNEY-PROBE` diagnostic and direct engine bypass once the
      UI path is proven.
- [x] Make the seam assertion target the selected join by ID, not list order.
- [x] Prove redaction type and opacity, crop bounds, exact source order, durable
      PNG output, project close/reopen, and all persisted mutations.
- [x] Replace fragile text/icon selectors with semantic keys or localized-safe
      selectors where practical.

## Verification and closeout

- [x] Run `flutter analyze --fatal-infos --fatal-warnings` with Flutter 3.44.7.
- [x] Run the focused Linux journey under Xvfb to green from a clean app state.
- [x] Inspect and terminate leaked repo-owned Cargo/Rust/Flutter/Dart/Gradle/
      Chromium/FFmpeg processes without touching unrelated user Chromium.
- [x] Update `CURRENT_EXECUTION_PLAN_REFERENCE.md` and
      `AGENT_NOTES_COMPLAINTS.md` with evidence and harsh findings.
- [x] Commit the completed Phase 6.1 change as a focused commit.
