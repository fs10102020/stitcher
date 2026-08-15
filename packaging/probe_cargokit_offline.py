#!/usr/bin/env python3
"""Probe the nested Cargokit runner with network-capable installs forbidden.

The probe uses a fake prepared Rustup/NDK toolchain and runs the real
``run_build_tool.sh`` plus Dart kernel compilation. The fake Rustup rejects
toolchain/target/SDK installation and accepts only a locked Cargo invocation
with ``CARGO_NET_OFFLINE=true``. This keeps the check representative without
starting a multi-ABI Android compile on a constrained developer machine.
"""

from __future__ import annotations

import argparse
import json
import os
import stat
import subprocess
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
RUNNER = ROOT / "apps" / "stitcher" / "rust_builder" / "cargokit" / "run_build_tool.sh"
FLUTTER_ROOT = ROOT / ".tooling" / "flutter-sdk" / "flutter"


def write_executable(path: Path, contents: str) -> None:
    path.write_text(contents, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def run_probe(root: Path, flutter_root: Path) -> dict[str, object]:
    with tempfile.TemporaryDirectory(prefix="stitcher-cargokit-offline-") as temporary:
        directory = Path(temporary)
        home = directory / "home"
        rustup_bin = home / ".cargo" / "bin" / "rustup"
        rustup_bin.parent.mkdir(parents=True)
        log_path = directory / "rustup.log"
        write_executable(
            rustup_bin,
            """#!/usr/bin/env bash
set -euo pipefail
log_file="${PROBE_RUSTUP_LOG:?}"
printf '%s\\n' "$*" >> "$log_file"
if [[ "$1" == "toolchain" && "$2" == "list" ]]; then
  printf 'stable (active)\\n'
  exit 0
fi
if [[ "$1" == "target" && "$2" == "list" ]]; then
  printf 'aarch64-linux-android\\n'
  exit 0
fi
if [[ "$1" == "run" ]]; then
  [[ "${CARGO_NET_OFFLINE:-}" == "true" ]] || { echo 'network-capable Cargo invocation' >&2; exit 91; }
  [[ " $* " == *' --locked '* ]] || { echo 'Cargo invocation was not locked' >&2; exit 92; }
  exit 0
fi
echo "forbidden Rustup installation command: $*" >&2
exit 93
""",
        )

        sdk = directory / "android-sdk"
        ndk_version = "28.2.13676358"
        ndk = sdk / "ndk" / ndk_version
        toolchain = ndk / "toolchains" / "llvm" / "prebuilt" / "linux-x86_64" / "bin"
        toolchain.mkdir(parents=True)
        (ndk / "package.xml").write_text("<package />\n", encoding="utf-8")
        for executable in ("llvm-ar", "clang", "clang++", "llvm-ranlib"):
            write_executable(toolchain / executable, "#!/usr/bin/env sh\nexit 0\n")
        java_home = directory / "java"
        java_home.mkdir()

        tool_temp = directory / "tool-temp"
        target_temp = directory / "target-temp"
        output = directory / "output"
        environment = os.environ.copy()
        environment.update(
            {
                "HOME": str(home),
                "PUB_CACHE": environment.get("PUB_CACHE", str(Path.home() / ".pub-cache")),
                "FLUTTER_ROOT": str(flutter_root),
                "CARGOKIT_OFFLINE": "1",
                "CARGOKIT_TOOL_TEMP_DIR": str(tool_temp),
                "CARGOKIT_ROOT_PROJECT_DIR": str(root / "apps" / "stitcher"),
                "CARGOKIT_MANIFEST_DIR": str(root / "crates" / "stitch_bridge"),
                "CARGOKIT_CONFIGURATION": "release",
                "CARGOKIT_TARGET_TEMP_DIR": str(target_temp),
                "CARGOKIT_OUTPUT_DIR": str(output),
                "CARGOKIT_NDK_VERSION": ndk_version,
                "CARGOKIT_SDK_DIR": str(sdk),
                "CARGOKIT_COMPILE_SDK_VERSION": "36",
                "CARGOKIT_MIN_SDK_VERSION": "21",
                "CARGOKIT_TARGET_PLATFORMS": "android-arm64",
                "CARGOKIT_JAVA_HOME": str(java_home),
                "PROBE_RUSTUP_LOG": str(log_path),
                "CARGO_NET_OFFLINE": "true",
                "SOURCE_DATE_EPOCH": "0",
            }
        )
        result = subprocess.run(
            [str(RUNNER), "build-gradle"],
            cwd=root,
            env=environment,
            text=True,
            capture_output=True,
            check=False,
            timeout=90,
        )
        log = log_path.read_text(encoding="utf-8") if log_path.is_file() else ""
        runner_text = RUNNER.read_text(encoding="utf-8")
        builder_text = (root / "apps/stitcher/rust_builder/cargokit/build_tool/lib/src/builder.dart").read_text(encoding="utf-8")
        return {
            "status": "passed" if result.returncode == 0 else "failed",
            "runnerLock": (root / "apps/stitcher/rust_builder/cargokit/build_tool/runner_pubspec.lock").name,
            "pubOffline": "pub get --offline" in runner_text,
            "pubEnforceLockfile": "--enforce-lockfile" in runner_text,
            "cargoOffline": "network-capable" not in result.stderr,
            "cargoLocked": "--locked" in builder_text and "--locked" in log,
            "forbiddenInstallAttempt": any(
                token in log for token in ("toolchain install", "target add", "cargo install", "sdkmanager")
            ),
            "rustupCalls": [line.split()[0:3] for line in log.splitlines() if line.strip()],
            "exitCode": result.returncode,
            "diagnostic": (result.stderr or result.stdout)[-1200:],
        }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--flutter-root", type=Path, default=FLUTTER_ROOT)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if not args.flutter_root.is_dir():
        parser.error(f"Flutter SDK is unavailable: {args.flutter_root}")
    receipt = run_probe(args.root.resolve(), args.flutter_root.resolve())
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(
            json.dumps(receipt, ensure_ascii=False, sort_keys=True, indent=2) + "\n",
            encoding="utf-8",
        )
    print(json.dumps(receipt, ensure_ascii=False, sort_keys=True))
    return 0 if receipt["status"] == "passed" and not receipt["forbiddenInstallAttempt"] and receipt["cargoLocked"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
