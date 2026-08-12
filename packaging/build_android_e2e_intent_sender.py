#!/usr/bin/env python3
"""Build a tiny API-34 share-intent sender used only by Android emulator evidence."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def run(*args: str, cwd: Path | None = None) -> None:
    subprocess.run(args, cwd=cwd, check=True)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--android-sdk", required=True, type=Path)
    parser.add_argument("--java-home", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()

    root = Path(__file__).resolve().parent
    source_root = root / "android_e2e_intent_sender"
    build_tools = args.android_sdk / "build-tools" / "36.0.0"
    android_jar = args.android_sdk / "platforms" / "android-34" / "android.jar"
    javac = args.java_home / "bin" / "javac"
    keytool = args.java_home / "bin" / "keytool"

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="stitcher-e2e-sender-") as raw_tmp:
        tmp = Path(raw_tmp)
        classes = tmp / "classes"
        dex = tmp / "dex"
        classes.mkdir()
        dex.mkdir()
        unsigned = tmp / "sender-unsigned.apk"
        keystore = tmp / "sender.keystore"

        run(
            str(javac),
            "-source",
            "17",
            "-target",
            "17",
            "-cp",
            str(android_jar),
            "-d",
            str(classes),
            str(source_root / "ShareIntentSender.java"),
        )
        run(
            str(build_tools / "d8"),
            "--lib",
            str(android_jar),
            "--output",
            str(dex),
            str(classes / "com/stitcher/e2esender/ShareIntentSender.class"),
        )
        run(
            str(build_tools / "aapt"),
            "package",
            "-f",
            "-M",
            str(source_root / "AndroidManifest.xml"),
            "-I",
            str(android_jar),
            "-F",
            str(unsigned),
        )
        run("zip", "-q", str(unsigned), "classes.dex", cwd=dex)
        run(
            str(keytool),
            "-genkeypair",
            "-keystore",
            str(keystore),
            "-storepass",
            "android",
            "-keypass",
            "android",
            "-alias",
            "sender",
            "-dname",
            "CN=Stitcher Android E2E Sender",
            "-keyalg",
            "RSA",
            "-validity",
            "10000",
        )
        run(
            str(build_tools / "apksigner"),
            "sign",
            "--ks",
            str(keystore),
            "--ks-pass",
            "pass:android",
            "--key-pass",
            "pass:android",
            "--out",
            str(args.output),
            str(unsigned),
        )


if __name__ == "__main__":
    main()
