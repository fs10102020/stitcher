#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" -ne 8 ]]; then
  echo "usage: build_appimage.sh BUNDLE_DIR CLI_PATH OUTPUT_DIR VERSION ARCH SOURCE_DATE_EPOCH GIT_SHA FLUTTER_VERSION" >&2
  exit 2
fi

bundle_dir="$1"
cli_path="$2"
output_dir="$3"
version="$4"
architecture="$5"
source_date_epoch="$6"
git_sha="$7"
flutter_version="$8"

[[ "$version" =~ ^[0-9A-Za-z][0-9A-Za-z._+-]*$ ]] || { echo "Unsafe package version: $version" >&2; exit 2; }
[[ "$architecture" =~ ^[0-9A-Za-z_-]+$ ]] || { echo "Unsafe package architecture: $architecture" >&2; exit 2; }
[[ "$source_date_epoch" =~ ^[0-9]+$ ]] || { echo "SOURCE_DATE_EPOCH must be an integer." >&2; exit 2; }
[[ -x "$bundle_dir/stitcher" && -d "$bundle_dir/data" && -d "$bundle_dir/lib" ]] || { echo "Incomplete Flutter bundle: $bundle_dir" >&2; exit 1; }
[[ -x "$cli_path" ]] || { echo "Release CLI is missing or not executable: $cli_path" >&2; exit 1; }

mkdir -p "$output_dir"
output_dir="$(realpath "$output_dir")"
bundle_dir="$(realpath "$bundle_dir")"
cli_path="$(realpath "$cli_path")"

linuxdeploy="${LINUXDEPLOY:-}"
if [[ -z "$linuxdeploy" ]]; then
  linuxdeploy="$(command -v linuxdeploy || true)"
fi
[[ -n "$linuxdeploy" && -x "$linuxdeploy" ]] || {
  echo "Set LINUXDEPLOY to an executable, checksum-verified linuxdeploy AppImage." >&2
  exit 1
}
linuxdeploy_header="$(dd if="$linuxdeploy" bs=1 count=11 status=none | od -An -tx1 | tr -d ' \n')"
[[ "$linuxdeploy_header" == "7f454c4602010100414902" ]] || {
  echo "LINUXDEPLOY must point to a type-2 x86_64 linuxdeploy AppImage." >&2
  exit 1
}

stage_root="$(mktemp -d "${TMPDIR:-/tmp}/stitcher-appimage.XXXXXX")"
appdir="$stage_root/CrossPlatformStitch.AppDir"
cleanup() { rm -rf -- "$stage_root"; }
trap cleanup EXIT
app_root="$appdir/usr/lib/cross-platform-stitch"
custom_apprun="$stage_root/AppRun"
mkdir -p "$app_root" "$appdir/usr/bin"
cp -a "$bundle_dir/." "$app_root/"
install -m 0755 "$cli_path" "$appdir/usr/bin/stitch-cli"
install -Dm644 "$(dirname "$0")/com.crossplatformstitch.Stitcher.desktop" "$appdir/usr/share/applications/com.crossplatformstitch.Stitcher.desktop"
install -Dm644 "$(dirname "$0")/com.crossplatformstitch.Stitcher.metainfo.xml" "$appdir/usr/share/metainfo/com.crossplatformstitch.Stitcher.metainfo.xml"
install -Dm644 "$(dirname "$0")/com.crossplatformstitch.Stitcher.svg" "$appdir/usr/share/icons/hicolor/scalable/apps/com.crossplatformstitch.Stitcher.svg"
install -Dm644 "$(dirname "$0")/../../LICENSE" "$appdir/usr/share/licenses/cross-platform-stitch/LICENSE"
cat > "$custom_apprun" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
here="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
if [[ "${1:-}" == "--cli" ]]; then
  shift
  exec "$here/usr/bin/stitch-cli" "$@"
fi
export LD_LIBRARY_PATH="$here/usr/lib/cross-platform-stitch/lib:$here/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$here/usr/lib/cross-platform-stitch/stitcher" "$@"
EOF
chmod 0755 "$custom_apprun"
cat > "$appdir/usr/lib/cross-platform-stitch/BUILD-METADATA.txt" <<EOF
Product: Cross-Platform Stitch
Version: $version
Commit: $git_sha
Platform: linux-$architecture
Source-Date-Epoch: $source_date_epoch
Flutter: $flutter_version
Privacy-Policy: https://github.com/fs10102020/stitcher/blob/main/PRIVACY.md
Checksum-Manifest: https://github.com/fs10102020/stitcher/releases/download/v$version/stitcher-$version-SHA256SUMS.txt
SBOM: https://github.com/fs10102020/stitcher/releases/download/v$version/stitcher-$version-sbom.cdx.json
Provenance: https://github.com/fs10102020/stitcher/releases/download/v$version/stitcher-$version-provenance.json
EOF
find "$appdir" -exec touch -h --date="@$source_date_epoch" {} +

image_name="stitcher-${version}-linux-${architecture}.AppImage"
temporary_image="$output_dir/.${image_name}.tmp"
rm -f "$temporary_image"
SOURCE_DATE_EPOCH="$source_date_epoch" \
VERSION="$version" \
LDAI_OUTPUT="$temporary_image" \
NO_STRIP=1 \
  "$linuxdeploy" \
  --appimage-extract-and-run \
  --appdir "$appdir" \
  --deploy-deps-only "$app_root" \
  --deploy-deps-only "$appdir/usr/bin/stitch-cli" \
  --desktop-file "$(dirname "$0")/com.crossplatformstitch.Stitcher.desktop" \
  --icon-file "$(dirname "$0")/com.crossplatformstitch.Stitcher.svg" \
  --custom-apprun "$custom_apprun" \
  --output appimage
[[ -s "$temporary_image" ]] || {
  echo "linuxdeploy did not create the expected AppImage: $temporary_image" >&2
  exit 1
}
mv -f "$temporary_image" "$output_dir/$image_name"
chmod 0755 "$output_dir/$image_name"

header="$(dd if="$output_dir/$image_name" bs=1 count=11 status=none | od -An -tx1 | tr -d ' \n')"
[[ "$header" == "7f454c4602010100414902" ]] || {
  echo "The generated file is not a type-2 x86_64 AppImage." >&2
  exit 1
}

validation_root="$stage_root/validation"
mkdir -p "$validation_root"
(
  cd "$validation_root"
  "$output_dir/$image_name" --appimage-extract >/dev/null
)
[[ -x "$validation_root/squashfs-root/AppRun" \
  && -x "$validation_root/squashfs-root/usr/bin/stitch-cli" \
  && -x "$validation_root/squashfs-root/usr/lib/cross-platform-stitch/stitcher" \
  && -f "$validation_root/squashfs-root/usr/share/applications/com.crossplatformstitch.Stitcher.desktop" ]] || {
  echo "The generated AppImage is missing required application payloads." >&2
  exit 1
}
printf '%s  %s\n' "$(sha256sum "$output_dir/$image_name" | awk '{print $1}')" "$image_name" > "$output_dir/$image_name.sha256"
echo "Created $output_dir/$image_name"
