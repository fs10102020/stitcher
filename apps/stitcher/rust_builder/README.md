# Rust builder plugin

This private Flutter FFI plugin is build glue for `crates/stitch_bridge`.
Platform build files invoke the vendored Cargokit snapshot under `cargokit/` so
Flutter builds compile and package the Rust native library; product features
must use `apps/stitcher/lib/bridge/stitch_engine_gateway.dart`, not this plugin
or generated FRB APIs directly.

Do not upgrade Cargokit, Gradle, or Android Gradle Plugin independently. The
compatible versions and regeneration/build commands are documented in the
repository maintainer instructions and `CONTRIBUTING.md`.
