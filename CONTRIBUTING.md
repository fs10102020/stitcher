# Contributing

This repository is a Flutter application around a shared Rust engine. Flutter
owns product UI and bounded previews. Rust owns decoding, alignment, project
documents, full-resolution rendering, annotations, and export. Platform
packages own Android MediaStore/SAF behavior, desktop dialogs, folders, drag
and drop, sharing, and external media-process discovery. Full-resolution pixel
buffers must not cross the Flutter/Rust boundary.

Read [PLAN.md](PLAN.md) for current scope and evidence gaps. Read
[PRIVACY.md](PRIVACY.md) before changing permissions, storage, imports,
sharing, recording, cleanup, or store wording.

## Pinned Toolchains

Use the same versions as CI. The repository does not claim that a system-wide
Flutter installation is interchangeable with the CI SDK.

| Tool | Required version or setting |
| --- | --- |
| Rust | `1.96.0`, with `rustfmt` and `clippy` |
| Cargo parallelism | `CARGO_BUILD_JOBS=2` |
| Rayon parallelism | `RAYON_NUM_THREADS=2` |
| Flutter | `3.44.7`, stable channel |
| Flutter/Dart dependencies | `apps/stitcher/pubspec.lock` with `flutter pub get --enforce-lockfile` |
| Flutter Rust Bridge | `2.12.0` |
| `cargo-expand` | `1.0.124` |
| Android SDK | platform `android-36`, build-tools `36.0.0` |
| Android NDK | `28.2.13676358` |
| Android host JDK | `17` or newer JDK 17-compatible runtime |
| Android Gradle | wrapper `8.14.3`; do not upgrade it for this project |
| Android Gradle Plugin | `8.11.1`; do not upgrade it for this project |
| Android journey emulator | API 34, Google APIs, x86_64 |
| Windows packaging | Inno Setup `6.7.1` in CI |

Provisioned local tools, when available, live under `.tooling/`:

```bash
export PATH="$PWD/.tooling/flutter-sdk/flutter/bin:$PATH"
flutter --version
rustc --version
```

`.tooling/` is ignored and is not guaranteed in a clean checkout. If the
pinned FRB tools are not provisioned, install the exact versions rather than
using an unpinned latest binary:

```bash
cargo install cargo-expand --version 1.0.124 --locked
cargo install flutter_rust_bridge_codegen --version 2.12.0 --locked
```

Android builds also need `ANDROID_HOME`, `ANDROID_SDK_ROOT`, and `JAVA_HOME`
set to the intended SDK and JDK. CI installs SDK platform/build-tools
`36.0.0`, NDK `28.2.13676358`, and JDK 17 explicitly.

## Generated Sources

Generated sources are committed and must be regenerated from their pinned
inputs. Do not hand-edit FRB, Drift, localization, plugin registrant, or lock
file output.

From the repository root, after changing Rust bridge exports or signatures:

```bash
export PATH="$PWD/.tooling/flutter-sdk/flutter/bin:$PATH"
.tooling/frb-codegen/bin/flutter_rust_bridge_codegen generate
```

If the repository-local FRB binary is absent, use the pinned
`flutter_rust_bridge_codegen` executable installed above. The input modules
are declared in `flutter_rust_bridge.yaml`; features must call the gateway,
not generated APIs directly.

From `apps/stitcher/`, after changing Dart dependencies or Drift schema/query
definitions:

```bash
flutter pub get --enforce-lockfile
dart run build_runner build
flutter gen-l10n
```

`build_runner` no longer uses the removed `--delete-conflicting-outputs` flag.
The committed generated paths include the FRB bridge, `frb_generated.rs`,
localizations, the Drift database source, and `pubspec.lock`. On a clean
branch, inspect those paths with `git diff` and confirm generation produced no
uncommitted changes before opening a PR.

## Bounded Gates

Run Rust gates from the repository root with bounded parallelism and test
threads:

```bash
export CARGO_BUILD_JOBS=2
export RAYON_NUM_THREADS=2
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --all-features --locked -- -D warnings
cargo build --workspace --all-targets --all-features --locked
cargo test --workspace --all-features --locked -- --test-threads=2
cargo run --locked --bin stitch-cli -- --help
```

Run Flutter analysis and tests from `apps/stitcher/`:

```bash
flutter pub get --enforce-lockfile
flutter analyze --fatal-infos --fatal-warnings
flutter test
flutter test ../../packages/stitcher_android/test
flutter test ../../packages/stitcher_desktop/test
flutter test ../../packages/stitcher_ios/test
flutter test ../../packages/stitcher_platform_api/test
flutter test ../../packages/stitcher_widgets/test
```

The package tests are intentionally invoked from the app directory so they use
the committed app lockfile. Flutter widget tests use `FakeAsync`; filesystem
work that needs real `dart:io` completion belongs in an ordinary test or in
`tester.runAsync(...)`.

Targeted coverage gates are separate from the ordinary test run and write only
ignored local reports. They intentionally run one Flutter test process at a
time because this host has limited RAM:

```bash
flutter test --coverage --branch-coverage --concurrency=1 \
  --coverage-path coverage/app.lcov.info test
flutter test --coverage --branch-coverage --concurrency=1 \
  --coverage-package=stitcher_android \
  --coverage-path coverage/android.lcov.info ../../packages/stitcher_android/test
flutter test --coverage --branch-coverage --concurrency=1 \
  --coverage-package=stitcher_desktop \
  --coverage-path coverage/desktop.lcov.info ../../packages/stitcher_desktop/test
flutter test --coverage --branch-coverage --concurrency=1 \
  --coverage-package=stitcher_ios \
  --coverage-path coverage/ios.lcov.info ../../packages/stitcher_ios/test
flutter test --coverage --branch-coverage --concurrency=1 \
  --coverage-package=stitcher_platform_api \
  --coverage-path coverage/platform_api.lcov.info ../../packages/stitcher_platform_api/test
flutter test --coverage --branch-coverage --concurrency=1 \
  --coverage-package=stitcher_widgets \
  --coverage-path coverage/widgets.lcov.info ../../packages/stitcher_widgets/test

cd ../..
rustup component add llvm-tools-preview --toolchain 1.96.0
cargo install cargo-llvm-cov --version 0.8.7 --locked --jobs 1
mkdir -p target/coverage
CARGO_BUILD_JOBS=1 RAYON_NUM_THREADS=1 cargo llvm-cov \
  -p stitch_core -p stitch_render -p stitch_formats --all-features \
  --lcov --output-path target/coverage/rust_core_render.lcov \
  -- --test-threads=2
CARGO_BUILD_JOBS=1 RAYON_NUM_THREADS=1 cargo llvm-cov \
  -p stitch_bridge --all-features \
  --lcov --output-path target/coverage/rust_bridge.lcov \
  -- --test-threads=2
CARGO_BUILD_JOBS=1 RAYON_NUM_THREADS=1 cargo llvm-cov \
  -p stitch_cli --all-features \
  --lcov --output-path target/coverage/rust_cli.lcov \
  -- --test-threads=2
python3 packaging/validate_coverage.py
```

The checked-in contract is [packaging/coverage_contract.json](packaging/coverage_contract.json).
It gates 9 LCOV reports covering project/recovery validation, operation/cancellation
paths, bounded rendering, inpainting, mockups, codecs, CLI, release controls,
widgets, and Android/desktop/iOS/platform adapters. Generated
FRB, Drift, and localization sources remain visible in raw reports for audit
but are excluded from thresholds. Stable Rust cannot emit branch coverage with
`cargo-llvm-cov`; the Rust gate therefore uses line coverage plus explicit
branch-sensitive tests, while Flutter emits both line and branch LCOV.

Android host gates run from `apps/stitcher/android/` through the checked-in
wrapper (which pins Flutter/Dart, Android SDK, JDK, offline Cargokit on Rust
`1.96.0`, 1 Gradle worker, and a 768 MiB JVM heap; ensure the four Android Rust
std targets are installed once with `rustup target add --toolchain 1.96.0
aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
i686-linux-android`):

```bash
./run_host_gate.sh test
./run_host_gate.sh lint
# or run both serially:
./run_host_gate.sh both
```

Do not add `Platform.isAndroid` branches to feature code. Add platform behavior
to an adapter and expose a capability through `PlatformServiceBundle`.

## Integration Evidence

The Linux journey uses the real Rust engine and must run under a display server:

```bash
cd apps/stitcher
xvfb-run -a flutter test integration_test/app_journey_test.dart -d linux
```

It imports three managed sources and proves real analysis, seam editing,
redaction, crop, reorder, export durability, close/reopen, and portable JSON
persistence. Format acceptance is intentionally separate:

```bash
xvfb-run -a flutter test integration_test/export_formats_journey_test.dart -d linux
```

That target independently validates PNG, JPEG, lossless WebP, PDF, sliced-PNG,
and procedural device-mockup preview/export artifacts. (On a desktop session
without `xvfb-run`, run `flutter test integration_test/<target> -d linux`
against the active display.)
Integration tests must wait for routes to disappear before touching the
underlying route and must scroll lazy lists before finding off-screen controls.

Desktop recording evidence requires `ffmpeg` and `ffprobe` on `PATH` (or the
documented `STITCHER_FFMPEG`/`STITCHER_FFPROBE` overrides):

```bash
xvfb-run -a flutter test integration_test/video_recording_journey_test.dart -d linux
flutter test ../../packages/stitcher_desktop/test/video_fixture_test.dart
```

The fixture manifest test is independent of Flutter and should also be run
from the repository root. The desktop tests exercise real staging, selection,
quota, cancellation, malformed input, and cleanup; they must not be replaced
with mocks for release evidence.

The authoritative Android evidence uses the pinned API 34 x86_64 emulator and
a host driver so adb and real OS intents can be interleaved with product UI:

```bash
flutter drive \
  --driver=test_driver/android_permission_denial_driver.dart \
  --target=integration_test/android_product_journey_test.dart \
  -d emulator-5554 --no-enable-impeller \
  --dart-define=STITCHER_ANDROID_FULL_JOURNEY=true

# Clear app data and seeded evidence media before the independent full run.
flutter drive \
  --driver=test_driver/android_journey_driver.dart \
  --target=integration_test/android_product_journey_test.dart \
  -d emulator-5554 --no-enable-impeller \
  --dart-define=STITCHER_ANDROID_FULL_JOURNEY=true
```

The first run denies the real system photo prompt and checks actionable UI. The
second seeds real MediaStore images, proves contract v2, managed Rust project
creation/analysis, durable MediaStore export, reopen, and genuine
`ACTION_SEND`/`ACTION_SEND_MULTIPLE` queue semantics. It requires
`ANDROID_HOME` and `JAVA_HOME`; use the cleanup/reset steps in
`.github/workflows/checks.yml` rather than running the two commands back to
back against retained state. `android_smoke_test.dart` remains a smaller,
independent initialization diagnostic, not the parity oracle. Windows CI also
runs the desktop real-engine journeys on a Windows runner; local Linux
verification cannot substitute for that hosted result.

The Android recording journey is a separate host-driven target:

```bash
flutter drive \
  --driver=test_driver/android_video_recording_driver.dart \
  --target=integration_test/android_video_recording_test.dart \
  -d emulator-5554 --no-enable-impeller --no-pub
```

It proves native SDR staging and cleanup. PQ/HLG decoder failures are accepted
only as the typed limitation codes recorded by the target; a generic failure
or fabricated HDR success is a test failure.

Physical-device memory evidence is a separate, opt-in, serial runner. It never
starts an emulator and does not turn host RAM into device evidence:

```bash
python3 packaging/run_android_memory_evidence.py
```

The runner uses `.tooling/android-sdk/platform-tools/adb` when available (or
`STITCHER_ANDROID_ADB`), selects `STITCHER_ANDROID_DEVICE_ID` when supplied,
rejects emulator-only targets, and writes either
`target/android-memory-evidence/physical-device-receipt.json` or a typed
`physical-device-unavailable.json`. A successful receipt contains schema-1
Android process PSS, Dalvik/native heap, `/proc` RSS/high-water values, device
memory, bounded 64 MiB-budgeted long-output exports, and SDR/PQ/HLG staging
cleanup. It is debug-build evidence only; no production permission, telemetry,
network endpoint, or unbounded log stream is involved. The current local
probe found no connected device and therefore records
`reason: no_connected_device`.

## Fixtures and Benchmarks

Run the lightweight manifest contract test and deterministic engine correctness
separately from timing comparison:

```bash
python3 -m unittest discover -s fixtures -p 'test_*.py'
export CARGO_BUILD_JOBS=2
export RAYON_NUM_THREADS=2
cargo run --locked --bin stitch-cli -- benchmark fixtures/ --json
```

The correctness command checks grouping, order, statuses, offsets, seam hashes,
and expected output pixels. `fixtures/baseline.json` also contains the schema-2
warmed release summary: serial samples, median/p90/p95/MAD, process RSS
high-water data, and separate cancellation latency. The one-sided comparison
guards timing medians/tails; MAD is retained as a stability diagnostic.
Repeated timing requires
an optimized binary and `--release-timing`; debug timing is labelled and is not
a release performance claim. Schema-2 baseline comparison uses a one-sided
`--max-regression` allowance, while historical schema-1 files retain the old
two-sided tolerance parser. The manual `.github/workflows/benchmark.yml`
workflow remains advisory and non-blocking because CPU frequency and hosted
runner contention are not correctness signals. See
[fixtures/README.md](fixtures/README.md) before changing a manifest or
baseline.

## Pull Requests and CI

Quality gates run on pushes to `main`, pull requests to `main`, and manual
dispatch. They include:

- pinned Rust format, lint, build, and test gates;
- generated-source verification;
- `stitcher_widgets` and all local adapter package tests (`stitcher_android`, `stitcher_desktop`, `stitcher_ios`, `stitcher_platform_api`);
- Linux build and all three real-engine integration journeys (`app_journey_test.dart`, `export_formats_journey_test.dart`, `video_recording_journey_test.dart`);
- Android debug package, host tests (`./run_host_gate.sh test`), lint (`./run_host_gate.sh lint`), and API 34 permission/full-product
  journeys;
- Windows build, package/signature smoke, and scheduled desktop real-engine journeys;
- static package/release, feature-contract, and signing-policy validation; and
- 9 targeted Dart/Rust LCOV gates with generated bindings excluded.

The static release checks are intentionally not release builds:

```bash
python3 packaging/verify_release_version.py --self-consistent
python3 packaging/validate_feature_contract.py
python3 packaging/validate_distribution.py
python3 packaging/validate_signing_policy.py
python3 -m unittest discover -s packaging/tests -p 'test_*.py'
bash packaging/tests/verify_signed_tag_test.sh
```

`validate_distribution.py` checks checked-in recipes, metadata, workflow
contracts, shell/Python syntax, and synthetic release-package structures. It
does not build Flutter, Cargo, Android, Linux, or Windows artifacts. Full
release builds are kept in the separate release workflow.

## Privacy Review Checklist

Before merging a change that touches user data or a distribution claim:

- identify every new source, metadata, cache, temporary file, and export path;
- state whether it is managed, referenced, temporary, durable, or disposable;
- document cleanup timing, process-death behavior, and path-bounded deletion;
- verify permissions and capability flags remain least-privilege;
- verify no full-resolution pixels cross FRB and no Android URI reaches Rust;
- update `PRIVACY.md` and affected store/release wording;
- confirm no account, analytics, telemetry, cloud-processing, or network claim
  was added without implementation evidence; and
- run the static distribution validation before requesting review.

Changes to project JSON follow the no-migration policy in [PLAN.md](PLAN.md):
reject old/future/malformed documents without mutation, bump the exact schema
version when required, and add tests for the rejection and recovery behavior.

## Release and Security

Use [RELEASING.md](RELEASING.md) for dry runs, signed tags, artifact checks,
secret handling, revocation, and rollback. Report security-sensitive issues
using the process in [SECURITY.md](SECURITY.md); do not put private media,
credentials, signing material, or exploit details in a public issue.
