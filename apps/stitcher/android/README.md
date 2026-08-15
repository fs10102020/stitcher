# Android host gates

Run the host-only Kotlin tests and lint gate through the checked-in wrapper:

```bash
./run_host_gate.sh test
./run_host_gate.sh lint
```

The wrapper resolves the repository-local pinned Flutter, Android SDK, and
JDK when they are provisioned, while honoring an explicitly exported
`FLUTTER_ROOT`, `ANDROID_HOME`, `ANDROID_SDK_ROOT`, or `JAVA_HOME`. It adds the
Flutter Dart executable to `PATH`, requires offline Cargokit resolution, caps
Gradle at one worker with a 768 MiB JVM heap, and bounds nested Cargo/Rayon
work at two jobs. `both` runs the two gates serially. It never starts an
emulator; API-34 product journeys remain a separate hosted/device workflow.

If the pinned tools are not installed locally, export their absolute paths
before invoking the wrapper. A missing tool fails with a direct setup error
instead of falling through to an unrelated `dart`, `FLUTTER_ROOT`, or Gradle
failure.
