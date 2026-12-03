# Release Evidence Ledger

This is a working-tree evidence ledger, not a completed immutable
release-candidate dossier. `TBD` means the evidence does not exist yet; it
must not be replaced with an assertion. Candidate fields remain open until a
single final SHA, signed artifacts, hosted quality run, and provider receipts
exist.

Expanded capability states are maintained separately in
[`packaging/capability_matrix.json`](packaging/capability_matrix.json). That
matrix distinguishes locally verified implementation, runtime-optional
backends, missing native/hosted receipts, and capabilities outside a
platform's target; it is validated by `validate_feature_contract.py`.

## Candidate

| Field | Value |
| --- | --- |
| Version | TBD |
| Candidate commit SHA | TBD |
| Quality gates run | TBD |
| Quality gates URL | TBD |
| Dry-run URL | TBD |
| Release workflow URL | TBD |
| Flutter version | `3.44.7` |
| Rust toolchain | `rust-toolchain.toml` |

## Platform Evidence

| Platform | Journey or install evidence | Artifact hashes | Signer identity |
| --- | --- | --- | --- |
| Android APK | TBD | TBD | Pinned digest: TBD |
| Android AAB | TBD | TBD | Pinned digest: TBD |
| Linux AppImage | TBD | TBD | TBD |
| Linux Flatpak | TBD | TBD | TBD |
| Linux AUR | TBD | TBD | N/A |
| Windows installer | TBD | TBD | Pinned thumbprint: TBD |
| Windows MSIX | TBD | TBD | Pinned thumbprint: TBD |

## Required Checks

- [ ] Source SHA, version, package identity, architecture, and source epoch agree.
- [ ] Downloaded artifacts were rehashed and reverified from the exact candidate SHA.
- [ ] APK and AAB signer certificates match the pinned digest.
- [ ] Installer and MSIX signatures match the pinned thumbprint.
- [ ] Native install and smoke journeys passed for every advertised package.
- [ ] SBOM, licenses, attestations, and signed checksum provenance were attached.

## Security-Control Evidence

Local controls present in this worktree:

- `packaging/validate_signing_policy.py` accepts only exact 40/64-hex
  fingerprints or the explicit `status: pending` bootstrap state; production
  mode rejects pending enrollment.
- `packaging/verify_signed_tag.sh` consumes that same allowlist, requires an
  annotated tag and GitHub-valid signature, extracts the full issuer
  fingerprint, and rejects email-only identity matching.
- `.github/workflows/release.yml` declares `android-signing`,
  `windows-signing`, and `release-publish` environments, keeps workflow-level
  permissions read-only, and scopes publication write access to the publish
  job.
- `.github/CODEOWNERS`, `SECURITY.md`, and
  `.github/REPOSITORY_SECURITY_BASELINE.md` document the review and private
  reporting boundary without inventing a security mailbox.
- `packaging/verify_android_package.py` is wired into both the platform build
  and downloaded-artifact publication paths. It requires one matching APK/AAB
  signer digest, exact package/version/version-code/ABI/permission metadata,
  and the shared bounded content policy.
- `packaging/verify_release_assets.py` receives the candidate commit, source
  epoch, and Flutter version for desktop metadata checks. The release workflow
  also extracts AppImage/Flatpak payloads and scans their trees before upload
  or publication.
- `packaging/generate_sbom.py` produces a deterministic, path-free CycloneDX
  1.5 document from the Cargo/pub/Gradle/toolchain/action inputs. The current
  local document contains 482 components, preserves `NOASSERTION` license
  records with review evidence, and two generations with the same commit,
  source epoch, and Flutter version were byte-identical.
- `packaging/generate_provenance.py` binds the exact platform payloads,
  checksum sidecars, and SBOM digest to the candidate commit, source epoch,
  and Flutter version. Its local signature block is intentionally `blocked`
  while `RELEASE_SIGNERS` is pending; it does not pretend to be a production
  signature.
- `apps/stitcher/android/app/gradle.lockfile` covers the debug/release
  compile/runtime classpaths, and the root build pins Flutter's dynamic
  integration-test AndroidX ranges. The one-worker offline Android host test
  passed with the repository's full JDK and a 768 MiB Gradle heap.
- Historical local receipts previously written under `target/`
  (`target/cargokit-offline-receipt.json`, `target/store-validation-receipt.json`,
  `target/fdroid-network-restricted-receipt.json`, and
  `target/coverage/rust_*.lcov`) are ignored build outputs and were subsequently
  cleared from disk; regenerate them on the target candidate SHA before release.
  When previously generated locally, they recorded:
  - offline Cargokit with locked Cargo and no toolchain/SDK installation;
  - AppStream pedantic validation, exact Flatpak ID/sandbox policy,
    release-shaped AUR `makepkg --printsrcinfo`, monotonic MSIX sequence,
    stable privacy URL, listing files, screenshot dimensions, and the 1024x500
    feature graphic (with provider/native-install gaps kept separate); and
  - `builder_unavailable:fdroid` on a host with `bwrap` and no `fdroidserver`.
- `apps/stitcher/android/run_host_gate.sh` now provides the reproducible local
  host gate used by both Android Gradle checks. Its unit gate passed in 5m01s
  with 200 tasks (4 executed), and its lint gate passed in 2m27s with 454
  tasks (18 executed), both with one Gradle worker, a 768 MiB JVM heap, offline
  Cargokit, and bounded Cargo/Rayon settings. This is host evidence, not a
  physical-device or signed-APK receipt.

External settings still open and therefore not release evidence:

- no exact signer fingerprint is enrolled; `RELEASE_SIGNERS` is intentionally
  `status: pending`;
- GitHub branch protection, required `Quality gates`, CODEOWNERS enforcement,
  environment approval/tag rules, and private vulnerability reporting have not
  been verified through repository administration;
- no signed tag or hosted release workflow exists to exercise these controls;
- no hosted GitHub provenance attestation or clean-cache package/install
  dossier exists yet, so local SBOM/provenance/lock receipts are not being
  misrepresented as final release evidence.
- no physical Android target, Windows native runner, clean Arch package
  environment, F-Droid builder, Flathub namespace approval, Play/Microsoft
  Store submission, or two-person provider review exists in this worktree.

## Working-Tree Feature Evidence

The following historical local evidence was recorded on this host prior to
committing `e0ce7a7` on `codex/phase-9-release-hardening`. It is intentionally
not presented as release-candidate evidence until a final SHA, hosted Quality
gates run, and artifact dossier exist (local `target/` receipts and Rust LCOV
files were cleared from disk and must be regenerated):

- `python3 -m unittest discover -s fixtures -p 'test_*.py'` validates the
  checked-in SDR/PQ/HLG recording manifest, hashes, timestamps, selected-frame
  contract, direction boundaries, and HDR probe expectations.
- `flutter test ../../packages/stitcher_desktop/test/video_fixture_test.dart`
  passes real `ffmpeg`/`ffprobe` staging for SDR/PQ/HLG plus quota,
  cancellation, malformed-input, source-retention, and staging-cleanup cases.
- `xvfb-run -a flutter test integration_test/video_recording_journey_test.dart
  -d linux` passes the real desktop-to-Rust selector journey for all three
  fixtures, including forward/reverse segments and pause/direction-change
  boundaries.
- The pinned API 34 x86_64 emulator host driver passes native SDR staging with
  nine frames and complete cleanup. Its receipt records typed
  `video_decode_failed` limitations for PQ and HLG on that system image; it
  does not convert a decoder failure into a false success.
- The Rust HDR probe test passes the committed PQ/HLG tone-mapping pixel
  contract. The low-memory Android run uses a 1.5 GiB emulator and Gradle
  `-Xmx2G`, one worker, and no daemon; the emulator is stopped after the run.
- `CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2 cargo test -p stitch_render --
  --test-threads=2` passes all 19 renderer unit tests and 35 integration
  tests, including the all-types annotation fixture at 0.5x/1x/2x, exact
  opaque redaction, CJK/overlay/effect region checks, forced-stripe effect
  invariance, and seam-band assertions.
- `flutter analyze --fatal-infos --fatal-warnings
  lib/features/annotation_editor/annotation_editor_screen.dart
  test/annotation_editor_test.dart` and the focused annotation test pass. The
  test captures compact, expanded, and non-zero-crop goldens from the shared
  fixture, loads the real project-relative overlay asset, and covers the
  editor's save/preview contracts.
- The targeted coverage contract passes against app, Android, desktop,
  platform-API, `stitch_core`/`stitch_render`, and `stitch_bridge` LCOV reports.
  Observed targets include project bootstrap 93.9%/80.0% line/branch,
  operation consumer 84.2%/65.6%, annotation editor 80.7%/63.5%, Android
  adapter 62.4%/51.0%, desktop video import 87.9%/67.3%, Rust project
  validation 85.8% line, Rust annotations 90.7% line, and bridge operation
  handling 92.0% line. Generated bindings are visible in raw reports but
  excluded by `packaging/coverage_contract.json`.
- A local optimized CLI benchmark run used two serial warm-ups, seven measured
  passes, and five separate cancellation probes under
  `CARGO_BUILD_JOBS=1 RAYON_NUM_THREADS=1`. It produced schema-2 distributions
  for all six image categories, 8,680 KiB process peak RSS, 2,193.048 ms total
  median / 2,216.901 ms p95, and 0.0956 ms cancellation median / 0.1089 ms
  p95. This is host-local advisory evidence; it is not a release gate or a
  cross-machine throughput claim.
- `python3 packaging/run_android_memory_evidence.py` was run with the pinned
  adb executable. It produced a schema-1 typed unavailable receipt with
  `reason: no_connected_device`; no emulator was booted and no physical-device
  memory value is claimed. The debug sampler and host-driver path are covered
  by the Android unit/adapter gates, but this remains an external-device gap.
- `python3 packaging/run_opencv_reference.py` produced a schema-1 `passed`
  receipt from the checked-in tiny patterned pairs: both phase-correlation
  offsets were approximately 48.12 px, NCC was 1.0, and the harness stayed
  outside production dependencies. Its tests also cover unavailable `cv2`,
  missing/bad fixtures, and bounded input rejection.
- `CARGO_BUILD_JOBS=1 RAYON_NUM_THREADS=1 cargo test -p stitch_formats
  --all-targets --offline -- --test-threads=1` passed the shared format suite
  plus four codec-boundary tests. Real lossless WebP decodes to RGBA8;
  malformed/oversized WebP and oversized AVIF are rejected before allocation;
  AVIF probing returns a typed native-decoder gap; and HEIF/HEIC signatures
  return a typed unavailable error without JPEG relabeling.
- `flutter test ../../packages/stitcher_platform_api/test
  ../../packages/stitcher_desktop/test ../../packages/stitcher_ios/test`
  passed 65 of 66 tests (including the expanded MIME helper, streamed
  cloud/plugin bounds/cancellation/recovery, and iOS Photos adapter contract),
  while the real loopback Chromium CDP capture test remains an open 15-second
  timeout (an earlier claim that all 66 tests and serial CDP reruns passed was
  retracted after reproduction showed Chromium's HTTP network service stalling
  before connecting to loopback). `flutter test ../../packages/stitcher_android/test
  ../../packages/stitcher_widgets/test` passed 22 tests. The full app suite
  passed 97 tests after refreshing six intentional goldens for the Tools
  destination and generative-removal fixture.
- The serialized local closure gate passed Rust format/clippy/build/test and
  CLI checks, 34 packaging tests (33 pre-timestamp fix), 9 fixture tests, the
  feature/distribution validators, Flutter analysis, the 97-test app suite, 65
  of 66 platform/desktop/iOS tests, the Linux debug build, and the real Linux
  integration journey. This remains local evidence only until a final SHA and
  hosted Quality run exist.
- The pinned Android host test gate passed with one Gradle worker and a 768 MiB
  JVM cap; `:app:lintDebug` also passed after supplying the repository Flutter
  root and Dart path required by the nested Cargokit scripts. The direct
  Gradle invocation initially failed with `dart: command not found` and then
  `FLUTTER_ROOT: unbound variable`; those are recorded setup failures, not
  code-quality receipts. The Linux debug bundle built successfully, and the
  real Linux integration journey passed with `+1` and `All tests passed!`.
- `flutter analyze --fatal-infos --fatal-warnings` passed after the final
  product changes, and the final handoff includes `git diff --check`. The
  targeted index-recovery suites now pass 8 tests without Drift warning output;
  the test-only suppression is scoped to those deliberate multi-instance
  files and production diagnostics remain enabled.
- `packaging/run_store_validation.py` passed the local store contract and
  wrote `target/store-validation-receipt.json`: AppStream pedantic validation,
  Flatpak policy, release-shaped AUR `.SRCINFO`, MSIX version sequencing,
  listing assets, and feature-graphic dimensions all passed. The receipt keeps
  provider and native-install gaps separate. The release-shaped Linux tar
  bundle also passed checksum, extraction, CLI-help, and exact metadata-
  consumer smoke checks with `target/release/stitch-cli`; its xz compressor
  peaked at roughly 98 MiB RSS under the new `-6` preset. It is not a signed
  release artifact.

## Open Exceptions

- No hosted Quality gates run currently validates the `codex/phase-9-release-hardening` candidate.
- No signed release candidate, tag, or published release exists.
- Windows runner and Android release-signing evidence remain pending.
- Local Android API 34 permission-denial and full MediaStore/project/export/
  reopen/share-intent journeys passed at `d3f47e5`; this is source-level
  evidence, not signed-artifact or hosted final-SHA evidence.
- No physical Android device has yet supplied long-output or recording memory
  measurements; the pinned adb probe previously reported `no_connected_device`.
  The emulator result is a bounded smoke/journey result only.
- Expanded Phase 8 code gaps are now implemented and locally verified
  (2026-12-03):
  - Android `MediaProjectionForegroundService` (`foregroundServiceType="mediaProjection"`,
    non-exported) acquires `MediaProjection` strictly after `startForeground()`,
    with `AndroidManifest.xml`, `verify_android_package.py`, `validate_distribution.py`,
    and `AndroidScreenCaptureTest` aligned and passing `run_host_gate.sh both`
    (`:app:testDebugUnitTest` + `:app:lintDebug`, `BUILD SUCCESSFUL`).
  - Desktop live capture replaces the invalid `ffmpeg -f pipewire -i 0`
    Wayland command with `xdg-desktop-portal` (`org.freedesktop.portal.ScreenCast`)
    D-Bus negotiation + PipeWire GStreamer (`gst-launch-1.0 -e pipewiresrc`)
    capture, and adds graceful `'q\n'` stdin finalization + `gdigrab`/`ddagrab`
    handling on Windows.
  - Rust `stitch_render::mockup` implements real Lanczos3 + rounded-corner SDF
    + linear-light device-frame compositing across all 3 embedded mockups,
    exposed through FRB (`export_project_mockup`), `stitch-cli mockup`, and
    interactive Tools export with fit-mode selection.
  - `AdvancedToolsScreen` wires live-capture video and web-capture PNG handoffs
    directly into `ManualImportScreen` (via `LocalVideoStagingService` on
    desktop and Android) with safe temporary-file ownership transfer.
  - Desktop Cloud Sync and Plugin Catalog are wired through runtime-configurable
    HTTPS + session-only bearer-token services and Tools configuration dialogs
    (persisting only non-secret endpoint URLs; tokens stay strictly in memory
    and are redacted in `toString()`).
  - `apps/stitcher/ios/` Flutter Runner target + `packages/stitcher_ios/ios/stitcher_ios.podspec`
    + static validation tests (`packaging/tests/test_ios_target.py`) are added
    and verified locally.
  - Full local verification pass (2026-12-03): Rust `cargo fmt`,
    `cargo clippy -D warnings`, all 298 Rust tests across all 5 crates,
    `stitch-cli benchmark fixtures/ --json` (after excluding non-benchmark
    `codecs`/`color-reference`/`opencv-reference` fixture dirs), `flutter analyze`
    (0 issues), full Flutter app suite + all 5 package suites (70/70 desktop,
    20/20 android, 3/3 iOS, 8/8 platform_api, 6/6 widgets), Linux debug build +
    all 3 real-engine Linux integration journeys (`app_journey_test.dart`,
    `video_recording_journey_test.dart`, `export_formats_journey_test.dart`),
    41 packaging tests + 9 fixture tests + signed-tag shell tests, regenerated
    `target/release-evidence/` receipts (`cargokit-offline-receipt.json: passed`,
    `store-validation-receipt.json: passed`, `fdroid-network-restricted-receipt.json: unavailable`),
    and all 6 Dart/Rust LCOV reports passing `packaging/validate_coverage.py`.
  - Remaining external/hardware items that cannot be executed locally on this
    Linux workstation: physical Android API 34 live-capture/profiling, native
    Windows/macOS/iOS execution, a live Chromium binary for the real CDP
    loopback test (Chromium is not installed on this host), hosted CI/release
    signing, and store publication.

## Hosted repository audit — 2026-08-15

The GitHub API was queried read-only for `fs10102020/stitcher`. The remote
`main` branch is `0bda82cf468a268bb6f904cbee9bfb1c1b860863`; the local
`audit/remediation` ref is `3f3d3be97d60f6509590f79ccf1c936596abcb0e` and its
large implementation diff is not pushed. `main` has no branch-protection
record, no rulesets, no environments, no remote `.github/CODEOWNERS`, and no
check runs or statuses. Secret scanning and push protection are enabled;
Dependabot security updates are disabled. These facts keep the governance
items open; they do not turn the local baseline into a pass.

The historical hosted-failure review also found a remaining local release
defect: the Windows installer/MSIX scripts and release workflow still allow or
default to an HTTP timestamp URL. The fix and its hosted verification are
now applied locally: both scripts are HTTPS-only, release fallback is HTTPS,
the Windows smoke path passes an explicit HTTPS URL, and the 34-test packaging
suite includes a regression check. Hosted SignTool/certificate/timestamp
verification is intentionally not claimed here because this candidate is not
pushed. A historical failed log exposed a signing password; its value is
omitted, and any required credential rotation remains an owner-controlled
security action.
