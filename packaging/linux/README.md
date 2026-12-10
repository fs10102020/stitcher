# Linux distribution notes

## Flatpak filesystem access

The Flatpak manifest deliberately does not grant access to the user's home
directory or host filesystem. It grants read-only access to `xdg-pictures` so
recent-screenshot discovery can inspect the standard Pictures location.

Manual imports, export destinations, and watched folders outside Pictures must
be selected through the desktop file chooser portal. Selecting a watched folder
is the user's explicit grant; if the desktop does not persist that portal grant,
the app will ask the user to select the folder again after restart. Do not add
`--filesystem=home` to work around a portal or adapter bug.

The AUR package declares `ffmpeg` as a runtime dependency because desktop
recording import (and X11 live capture) uses `ffmpeg` and its bundled `ffprobe`
executable. The AppImage and Flatpak artifacts do not currently bundle that
backend; their video capability remains hidden unless a supported backend is
supplied by the runtime environment.

## Optional desktop Tools runtime prerequisites

None of the optional desktop Tools binaries are bundled in the Linux tar,
AppImage, Flatpak, or AUR packages; each feature checks availability at runtime
and reports a typed unavailable state when its external tool is absent:

- **Wayland live capture:** requires `xdg-desktop-portal` ScreenCast plus
  GStreamer (`gst-launch-1.0` with `pipewiresrc` and `x264enc`, `openh264enc`,
  or `vp8enc`). X11 live capture falls back to user-installed `ffmpeg`
  (`x11grab`). Inside Flatpak, `--talk-name=org.freedesktop.portal.*` exposes
  portals, while live capture remains unavailable unless the runtime supplies
  the required GStreamer/PipeWire or FFmpeg executables.
- **Web-page capture:** requires a user-installed Chromium-family browser (CDP)
  or Firefox (W3C WebDriver BiDi), launched in an isolated temporary profile.
- **Local OCR:** requires user-installed `tesseract` (and desired language
  packs discovered via `tesseract --list-langs`).
- **Device mockups:** rendered procedurally in pure Rust (`stitch_render`) with
  no external runtime dependencies.

## Publishing the AUR recipe

The checked-in `aur/PKGBUILD` is an input template and intentionally cannot pass
source verification. After `package_bundle.sh` creates the immutable release
archive and its checksum sidecar, render the publication recipe with:

```bash
release_version="$(python3 packaging/verify_release_version.py --print-current)"
python3 packaging/linux/aur/render_pkgbuild.py \
  "${release_version}" \
  "dist/linux/stitcher-${release_version}-linux-x86_64.tar.xz" \
  "dist/linux/stitcher-${release_version}-linux-x86_64.PKGBUILD"
```

The renderer verifies the archive against its `.sha256` sidecar and computes
checksums for the three tag-pinned desktop assets. On an Arch system, finish the
AUR source package only after both commands pass:

```bash
makepkg --verifysource -p "dist/linux/stitcher-${release_version}-linux-x86_64.PKGBUILD"
makepkg --printsrcinfo -p "dist/linux/stitcher-${release_version}-linux-x86_64.PKGBUILD" > dist/linux/.SRCINFO
python3 packaging/verify_srcinfo.py dist/linux/.SRCINFO --expected-version "${release_version}"
```

Publish the archive and checksum sidecar to the matching immutable GitHub
release before submitting the generated `PKGBUILD` and `.SRCINFO` to AUR.
The release workflow also publishes the versioned `.SRCINFO` beside the
archive, and uses `packaging/generate_srcinfo.py` only on builders that do not
ship Arch's `makepkg`.

The repository cannot prove a clean Arch install from a non-isolated desktop
host. `packaging/run_store_validation.py` exercises the `.SRCINFO` generator
and `makepkg --printsrcinfo` on a release-shaped fixture; the final package
install and AUR ownership receipt remain part of the manual store checklist in
`packaging/store/STORE_ACCEPTANCE.md`.
