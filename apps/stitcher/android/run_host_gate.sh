#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: run_host_gate.sh test|lint|both

Runs the Android host-only Gradle gates with the repository's bounded,
offline Cargokit environment. This script never boots an emulator.
EOF
}

gate="${1:-}"
case "${gate}" in
  test|lint|both) ;;
  *) usage; exit 2 ;;
esac

android_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${android_dir}/../../.." && pwd)"

if [[ -z "${FLUTTER_ROOT:-}" ]]; then
  bundled_flutter="${repo_root}/.tooling/flutter-sdk/flutter"
  if [[ -x "${bundled_flutter}/bin/cache/dart-sdk/bin/dart" ]]; then
    FLUTTER_ROOT="${bundled_flutter}"
  else
    echo "FLUTTER_ROOT is unset and the repository-local Flutter SDK is unavailable." >&2
    echo "Install the pinned SDK or export FLUTTER_ROOT before running this gate." >&2
    exit 1
  fi
fi

if [[ ! -x "${FLUTTER_ROOT}/bin/cache/dart-sdk/bin/dart" ]]; then
  echo "FLUTTER_ROOT does not contain the pinned Dart executable: ${FLUTTER_ROOT}" >&2
  exit 1
fi

: "${ANDROID_HOME:=${repo_root}/.tooling/android-sdk}"
: "${ANDROID_SDK_ROOT:=${ANDROID_HOME}}"
: "${JAVA_HOME:=${repo_root}/.tooling/jdk21/usr/lib/jvm/java-21-openjdk}"

if [[ ! -x "${ANDROID_HOME}/platform-tools/adb" ]]; then
  echo "ANDROID_HOME does not contain platform-tools/adb: ${ANDROID_HOME}" >&2
  exit 1
fi
if [[ ! -x "${JAVA_HOME}/bin/java" ]]; then
  echo "JAVA_HOME does not contain a Java runtime: ${JAVA_HOME}" >&2
  exit 1
fi

export FLUTTER_ROOT ANDROID_HOME ANDROID_SDK_ROOT JAVA_HOME
export PATH="${FLUTTER_ROOT}/bin:${FLUTTER_ROOT}/bin/cache/dart-sdk/bin:${PATH}"
export CARGOKIT_OFFLINE=1
export CARGO_BUILD_JOBS=2
export RAYON_NUM_THREADS=2
export GRADLE_OPTS="${GRADLE_OPTS:-} -Dorg.gradle.workers.max=1 -Dorg.gradle.jvmargs=-Xmx768m"

cd "${android_dir}"
run_test() {
  ./gradlew :app:testDebugUnitTest --no-daemon --stacktrace
}
run_lint() {
  ./gradlew :app:lintDebug --no-daemon --stacktrace
}

case "${gate}" in
  test) run_test ;;
  lint) run_lint ;;
  both)
    run_test
    run_lint
    ;;
esac
