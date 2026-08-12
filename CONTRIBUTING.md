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
flutter test ../../packages/stitcher_platform_api/test
flutter test ../../packages/stitcher_widgets/test
```

The package tests are intentionally invoked from the app directory so they use
the committed app lockfile. Flutter widget tests use `FakeAsync`; filesystem
work that needs real `dart:io` completion belongs in an ordinary test or in
`tester.runAsync(...)`.

Android host gates run from `apps/stitcher/android/`:

```bash
./gradlew :app:testDebugUnitTest --no-daemon --stacktrace
./gradlew :app:lintDebug --no-daemon --stacktrace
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

That target independently validates PNG, JPEG, PDF, and sliced-PNG artifacts.
Integration tests must wait for routes to disappear before touching the
underlying route and must scroll lazy lists before finding off-screen controls.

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
and expected output pixels. `fixtures/baseline.json` also contains elapsed-time
samples, but the current CLI only supports a one-run, two-sided tolerance. It
has no repeated-sample statistical or one-sided comparison mode. The manual
`.github/workflows/benchmark.yml` workflow therefore treats baseline comparison
as advisory and non-blocking. See [fixtures/README.md](fixtures/README.md)
before changing a manifest or baseline.

## Pull Requests and CI

Quality gates run on pushes to `main`, pull requests to `main`, and manual
dispatch. They include:

- pinned Rust format, lint, build, and test gates;
- generated-source verification;
- `stitcher_widgets` and all local adapter package tests;
- Linux build and real-engine integration;
- Android debug package, host tests, lint, and API 34 permission/full-product
  journeys;
- Windows build and package/signature smoke; and
- static package/release validation.

The static release checks are intentionally not release builds:

```bash
python3 packaging/verify_release_version.py --self-consistent
python3 packaging/validate_distribution.py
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
