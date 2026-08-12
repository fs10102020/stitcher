# Active Phase TODO — Phase 6.2 Format Acceptance Journeys

Objective: replace implicit “PNG export means export works” coverage with four
focused, independently diagnosable real-engine product journeys for PNG, JPEG,
PDF, and sliced PNG. Keep each test narrow; do not create one stateful mega-test.

## Contract discovery

- [x] Inventory current export UI keys, format selectors, desktop destination
      adapters, sliced-directory lifecycle, and Rust artifact contracts.
- [x] Identify the smallest deterministic fixture/project setup that can be
      reused as code (not shared mutable test state) across independent tests.
- [x] Define authoritative artifact checks per format: PNG signature/dimensions,
      JPEG SOI/EOI and decode, PDF header/page evidence, sliced receipt/files,
      ordering, and cleanup.

## Implementation

- [x] Add stable keys to format controls and terminal state only where product
      semantics need deterministic targeting.
- [x] Add one focused Linux real-engine journey each for PNG, JPEG, PDF, and
      sliced PNG; every test must create its own managed project and output area.
- [x] Exercise export through the visible Flutter screen and destination
      services; do not call generated FRB APIs or bypass the gateway/controller.
- [x] Validate actual artifacts rather than merely checking that a success
      widget appeared.
- [x] Make failures terminate immediately with wire code, operation state, and
      visible messages instead of waiting for a success-only timeout.
- [x] Keep runtime bounded and avoid repeating expensive smart analysis where a
      plain composition project proves the format contract more directly.

## Verification and closeout

- [x] Run analyzer and focused export/controller/widget tests with Flutter 3.44.7.
- [x] Run all four journeys independently under Xvfb, then as one test target.
- [x] Run the full Flutter suite and inspect for leaked repo-owned processes.
- [x] Update PLAN, execution plan, and harsh notes with exact evidence/gaps.
- [x] Commit Phase 6.2 as a focused commit, then replace this file for Phase 6.3.
