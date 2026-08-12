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
  no-migration policy, deferred features, and local retention behavior.
- Added a persisted Linux three-source editing journey covering seam correction,
  opaque redaction, crop, reorder, export, close, and reopen.
- Added independent real-engine PNG, JPEG, PDF, and sliced-PNG journeys with
  deterministic artifact validation.
- Added API 34 Android journeys for real photo-permission denial, MediaStore
  discovery/import/export, managed Rust project analysis, reopen, and genuine
  single/multiple share-intent intake with durable queue acknowledgement.
- Added a narrowly scoped, token-gated, read-only Android debug evidence seam;
  it is unavailable in non-debuggable builds.

## 0.1.0 Metadata Baseline

The repository currently carries `0.1.0` product metadata. No signed `v0.1.0`
tag or public release is recorded in the current repository history.
