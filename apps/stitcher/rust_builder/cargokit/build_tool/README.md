# Vendored Cargokit build tool

This directory is the vendored Cargokit build runner used by the local
`rust_builder` Flutter plugin to compile `crates/stitch_bridge`. It is build
infrastructure, not an application template; the `bin/` entry point invokes the
code under `lib/` during Flutter native builds.

The snapshot includes upstream support for optional signed precompiled binaries,
but this project does not configure `precompiled_binaries` and builds the Rust
crate locally. Keep dependency versions pinned and review changes together with
the Android Gradle/AGP constraints in the repository maintainer instructions.
