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
  local document (`target/release-evidence/sbom.cdx.json`, regenerated
  `2026-12-10`) contains `507` components, passes `validate_sbom` with `0`
  license violations (after dropping the unused `image/avif` feature and its
  `ravif`/`rav1e`/`libfuzzer-sys` `NCSA` transitive dependency), and preserves
  `NOASSERTION` license records with review evidence.
- `packaging/generate_provenance.py` binds the exact platform payloads,
  checksum sidecars, and SBOM digest to the candidate commit, source epoch,
  and Flutter version. Its local signature block is intentionally `blocked`
  while `RELEASE_SIGNERS` is pending; it does not pretend to be a production
  signature.
- `apps/stitcher/android/app/gradle.lockfile` covers the debug/release
  compile/runtime classpaths, and the root build pins Flutter's dynamic
  integration-test AndroidX ranges. Cargokit (`builder.dart`) reads
  `rust-toolchain.toml` (`1.96.0`) instead of hardcoding `stable`.
- Local receipts live under `target/release-evidence/` (ignored build outputs,
  regenerated `2026-12-10` on disk):
  - `target/release-evidence/sbom.cdx.json` (`507` components, deterministic, `0` license violations);
  - `target/release-evidence/cargokit-offline-receipt.json` (`status: passed`, `["run", "1.96.0", "cargo"]`, `cargoLocked: true`, `cargoOffline: true`, `pubOffline: true`, `pubEnforceLockfile: true`, `forbiddenInstallAttempt: false`);
  - `target/release-evidence/store-validation-receipt.json` (`status: passed`, `makepkgExitCode: 0`, `appstream.exitCode: 0`, `0` deprecated-tag warnings after migrating to `<developer>`, leaving only the expected pedantic `cid-contains-uppercase-letter`, Flatpak/MSIX/store-metadata checks passed, external gaps kept explicit); and
  - `target/release-evidence/fdroid-network-restricted-receipt.json` (`status: unavailable`, `reason: builder_unavailable:fdroid` on a host with `bwrap --unshare-net` and no `fdroidserver`).
- `apps/stitcher/android/run_host_gate.sh` provides the reproducible local
  host gate used by both Android Gradle checks. With the four Android Rust std
  targets installed on toolchain `1.96.0`, `./run_host_gate.sh both` passed
  both `:app:testDebugUnitTest` and `:app:lintDebug` (`BUILD SUCCESSFUL`) on
  `2026-12-10` with one Gradle worker, a 768 MiB JVM heap, offline Cargokit,
  and bounded Cargo/Rayon settings. This is host evidence, not a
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

### Latest Serial Local Verification (2026-12-10, Stage 2 Remediation on `codex/phase-9-release-hardening`)

The following local evidence was verified serially on `2026-12-10` on this CachyOS Linux workstation (not a hosted release-candidate dossier until committed, pushed, and validated by hosted CI):

- **Rust workspace (`CARGO_BUILD_JOBS=2 RAYON_NUM_THREADS=2`, `--test-threads=2`)**:
  - `cargo fmt --all -- --check`: PASS.
  - `cargo clippy --workspace --all-targets --all-features --locked -- -D warnings`: PASS (`0` warnings).
  - `cargo test --workspace --all-features --locked -- --test-threads=2`: **370 passed, 0 failed, 0 ignored** (`stitch_bridge` 74, `stitch_cli` 27, `stitch_core` 123 + 4 `property_invariants`, `stitch_formats` 45 + 4 `codec_fixtures` + 5 `error_categories`, `stitch_render` 47 + 41 `rendering`), covering schema v7, lossless WebP export, Display P3/cICP/ICC/PQ/HLG color, Telea FMM + Criminisi 7×7 inpainting, procedural studio mockups, alignment/grouping/floating/seam DP, and deadlock-free read-locked export.
  - `cargo run --locked --bin stitch-cli -- benchmark fixtures/ --json`: PASS (`6/6` categories, `18` sources, all `expectedMatch: true`).
- **Flutter analysis, goldens, app & all 5 package suites**:
  - `flutter gen-l10n`, `flutter pub get --enforce-lockfile`, and `flutter analyze --fatal-infos --fatal-warnings`: PASS (`0` issues).
  - App suite (`flutter test` from `apps/stitcher/`): **150/150 PASS** (including refreshed Registration Slate & Optical Teal goldens, new `home_shell_desktop_dark.png`, WCAG 2.2 AA contrast invariants, reduced-motion, RTL, keyboard shortcuts, and ICU en/es plural tests).
  - Package suites (5/5): **145 passed, 1 skipped [Chromium], 0 failed**:
    - `packages/stitcher_platform_api/test`: **13/13 PASS** (including Dart↔Rust `mockup.rs` geometry parity).
    - `packages/stitcher_desktop/test`: **94 passed, 1 skipped [Chromium], 0 failed** — verified in `-r expanded` output that both the **real Firefox 161 W3C WebDriver BiDi** loopback capture (no `--no-sandbox`) and **real `/usr/bin/tesseract`** OCR test executed and passed, alongside the deterministic loopback CDP WebSocket suite. (The 1 skipped test is the real Chromium binary loopback test because Chromium is not installed on this workstation.)
    - `packages/stitcher_android/test`: **20/20 PASS** (including all 43 `AndroidMediaErrorCode` wire names and idempotent non-throwing `LiveCaptureHandle.cancel()`).
    - `packages/stitcher_ios/test`: **5/5 PASS** (lazy project allocation, `Uuid.isValidUUID`, structured `{assets, skipped}`, index/temp/share/mockup wiring).
    - `packages/stitcher_widgets/test`: **13/13 PASS**.
- **Linux real-engine integration journeys (`flutter build linux --debug`, active Wayland/XWayland `-d linux`)**:
  - **8/8 PASS**: `app_journey_test.dart` (`1/1`), `export_formats_journey_test.dart` (`6/6`: PNG, JPEG, lossless WebP, PDF, sliced PNG, real-engine procedural device-mockup preview + export PNG), `video_recording_journey_test.dart` (`1/1`: SDR/PQ/HLG).
- **Android host gate (`apps/stitcher/android/run_host_gate.sh both`, `CARGOKIT_OFFLINE=1`)**:
  - `:app:testDebugUnitTest` + `:app:lintDebug`: **BUILD SUCCESSFUL** across all 4 Rust ABIs on toolchain `1.96.0`.
- **Packaging, fixtures, receipts & 9-report targeted LCOV coverage**:
  - `python3 -m unittest discover -s packaging/tests -p 'test_*.py'`: **47/47 OK (1 skipped [OpenCV])** (including `test_windows_target.py`, expanded `test_ios_target.py`, `test_artifact_content_policy.py`, `test_coverage_contract.py`, `test_sbom_provenance.py`). Python `cv2` is absent on this post-migration workstation, so `packaging/run_opencv_reference.py` emits a typed `unavailable` receipt locally (historical `passed` NCC 1.0 receipt recorded on `2026-08-15`).
  - `python3 -m unittest discover -s fixtures -p 'test_*.py'`: **9/9 OK**.
  - `verify_release_version.py --self-consistent`, `validate_feature_contract.py`, `validate_distribution.py 0.1.0`, `validate_signing_policy.py`, `verify_signed_tag_test.sh`: ALL PASS.
  - `python3 packaging/validate_coverage.py`: **PASS (`0` errors across all 9 LCOV reports)** — `apps/stitcher/coverage/{app,android,desktop,ios,platform_api,widgets}.lcov.info` and `target/coverage/{rust_core_render,rust_bridge,rust_cli}.lcov` (notably `video.rs` 99.63%, `annotations.rs` 97.33%, `tiled_canvas.rs` 91.29%, `inpaint.rs` 87.03%, `mockup.rs` 90.17%, `advanced_tools_screen.dart` 89.99%/66.67%, `advanced_services.dart` 86.19%/64.69%, `wayland_screen_cast.dart` 84.24%/75.32%, `web_capture_bidi.dart` 81.88%/53.45%, `stitcher_ios.dart` 90.16%/82.35%, `stitcher_widgets.dart` 93.93%/92.11%).

### Historical Local Baseline Evidence (2026-08-15 to 2026-12-03)

Retained for audit lineage (not presented as final release-candidate evidence):

- Local Android API 34 x86_64 emulator host drivers (`d3f47e5` / `e0ce7a7`): permission-denial UX, full MediaStore discovery/project/export/reopen/`ACTION_SEND`/`ACTION_SEND_MULTIPLE` journey, and native SDR recording staging (9 frames + cleanup) with typed `video_decode_failed` limitations for PQ/HLG on that system image.
- Local warmed release-mode CLI benchmark (`2026-08-15`, 2 warm-ups, 7 measured passes, 5 cancel probes, `CARGO_BUILD_JOBS=1 RAYON_NUM_THREADS=1`): schema-2 distributions across 6 categories, 8,680 KiB peak RSS, 2,193.048 ms total median / 2,216.901 ms p95, and 0.0956 ms cancellation median / 0.1089 ms p95 (host-local advisory evidence).
- `python3 packaging/run_android_memory_evidence.py`: schema-1 typed `physical_device_unavailable` receipt (`reason: no_connected_device`); no emulator was booted and no physical-device memory measurement is claimed.
- Historical `2026-08-15` `run_opencv_reference.py` run with OpenCV installed passed with ~48.12 px phase-correlation offsets and NCC `1.0`.
- Historical `2026-08-15` release-shaped Linux tar consumer smoke with `target/release/stitch-cli` and `xz -6` peaked at ~98 MiB RSS (vs ~692 MiB under `-9e`).

## Open Exceptions

- **Hosted CI account block**: Read-only GitHub API inspection on `2026-12-10` confirmed that GitHub Actions on `fs10102020/stitcher` has been blocked with `owner invocation blocked` since `2026-08-08` (with stuck queued Release run `#31248682619`), so zero hosted `Quality gates` check runs have executed on PR #1 (`0bda82c`) or `codex/phase-9-release-hardening` (`48d34ca` / Stage 2).
- No signed release candidate, tag, or published release exists (`RELEASE_SIGNERS` remains `status: pending`).
- Windows native runner (journeys, `ddagrab`/`gdigrab` capture, SignTool/Sectigo HTTPS timestamping, Inno/MSIX install/upgrade), macOS/Xcode native iOS build/PHPicker run, and Android release-signing evidence remain pending.
- Local Android API 34 permission-denial and full MediaStore/project/export/reopen/share-intent journeys passed at `d3f47e5`; this is source-level emulator evidence, not signed-artifact or hosted final-SHA evidence.
- No physical Android device has yet supplied long-output export, recording memory, live `MediaProjection`, or hardware PQ/HLG decode measurements (`no_connected_device`).
- Real Chromium binary loopback capture remains skipped locally (Chromium is not installed on this workstation; real Firefox 161 W3C WebDriver BiDi loopback + deterministic CDP WebSocket tests pass locally).
- Clean-environment AppImage/Flatpak/AUR installs, a genuine network-restricted `fdroidserver` build, provider namespace ownership (Flathub, AUR, Play, Microsoft Store), and two-person publication review remain external release gates.

## Hosted Repository Audit — 2026-12-10 (Superseding 2026-08-15 Snapshot)

- **Branch publication state**: The earlier `2026-08-15` snapshot noted `audit/remediation` (`3f3d3be`) as unpushed; that branch was merged into `main` (`0bda82c`, PR #1), and `codex/phase-9-release-hardening` was pushed to `origin` (`f1c57b0` and `48d34ca`, with Stage 2 remediation ready for commit/push).
- **Governance & security baseline (verified read-only `2026-12-10`)**: `main` remains unprotected (`404` on branch protection), no rulesets or named GitHub Environments (`android-signing`, `windows-signing`, `release-publish`) exist, remote `.github/CODEOWNERS` is not yet merged to `main`, Dependabot security updates are disabled, and Private Vulnerability Reporting activation is unverified externally. Secret scanning and push protection are enabled.
- **CI/workflow & Windows timestamping**: Stage 2 remediated the deterministic CI/packaging bugs discovered during the `2026-12-10` audit (switched Windows default TSA from DigiCert to `https://timestamp.sectigo.com` with strict HTTPS-only enforcement, dropped unused `image/avif` to fix the `NCSA` SBOM violation, synced `release.yml` to all 6 Android permissions, fixed Flatpak/AppImage/Windows extraction & dry-run `osslsigncode -CAfile` paths, upgraded all SHA-pinned Actions to Node-24 releases, and wired `stitcher_ios` + 9 LCOV reports into `checks.yml`). Hosted execution of these workflows remains blocked until the owner clears GitHub Actions `owner invocation blocked`.
- **Historical credential audit**: An expired `2026-08-08` failed Windows run log exposed a signing password value (never repeated in this repository or ledger). Owner-led verification and revocation/rotation remain required before any production signing attempt.
