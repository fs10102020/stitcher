#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" -ne 8 ]]; then
  echo "usage: build_flatpak.sh BUNDLE_DIR CLI_PATH OUTPUT_DIR VERSION ARCH SOURCE_DATE_EPOCH GIT_SHA FLUTTER_VERSION" >&2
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
runtime_version="${STITCHER_FLATPAK_RUNTIME_VERSION:-49}"
app_id="com.crossplatformstitch.Stitcher"

[[ "$version" =~ ^[0-9A-Za-z][0-9A-Za-z._+-]*$ ]] || { echo "Unsafe package version: $version" >&2; exit 2; }
[[ "$architecture" == "x86_64" ]] || { echo "Flatpak release packaging currently supports x86_64 only." >&2; exit 2; }
[[ "$source_date_epoch" =~ ^[0-9]+$ ]] || { echo "SOURCE_DATE_EPOCH must be an integer." >&2; exit 2; }
[[ "$runtime_version" =~ ^[0-9]+$ ]] || { echo "Unsafe Flatpak runtime version: $runtime_version" >&2; exit 2; }
[[ -x "$bundle_dir/stitcher" && -d "$bundle_dir/data" && -d "$bundle_dir/lib" ]] || { echo "Incomplete Flutter bundle: $bundle_dir" >&2; exit 1; }
[[ -x "$cli_path" ]] || { echo "Release CLI is missing or not executable: $cli_path" >&2; exit 1; }

for tool in flatpak flatpak-builder ostree python3 sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "Required Flatpak packaging tool is unavailable: $tool" >&2
    exit 1
  }
done
flatpak info "org.gnome.Platform//$runtime_version" >/dev/null 2>&1 || {
  echo "Install org.gnome.Platform//$runtime_version before building the release Flatpak." >&2
  exit 1
}
flatpak info "org.gnome.Sdk//$runtime_version" >/dev/null 2>&1 || {
  echo "Install org.gnome.Sdk//$runtime_version before building the release Flatpak." >&2
  exit 1
}

mkdir -p "$output_dir"
output_dir="$(realpath "$output_dir")"
bundle_dir="$(realpath "$bundle_dir")"
cli_path="$(realpath "$cli_path")"
script_dir="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

stage_root="$(mktemp -d "${TMPDIR:-/tmp}/stitcher-flatpak.XXXXXX")"
cleanup() { rm -rf -- "$stage_root"; }
trap cleanup EXIT

recipe_root="$stage_root/packaging/linux"
staged_bundle="$stage_root/apps/stitcher/build/linux/x64/release/bundle"
staged_cli_dir="$stage_root/target/release"
mkdir -p "$recipe_root" "$staged_bundle" "$staged_cli_dir"
cp -a "$bundle_dir/." "$staged_bundle/"
install -m 0755 "$cli_path" "$staged_cli_dir/stitch-cli"
for recipe in \
  com.crossplatformstitch.Stitcher.desktop \
  com.crossplatformstitch.Stitcher.metainfo.xml \
  com.crossplatformstitch.Stitcher.svg \
  com.crossplatformstitch.Stitcher.yml; do
  install -m 0644 "$script_dir/$recipe" "$recipe_root/$recipe"
done
# The manifest references ../../LICENSE relative to itself, which resolves
# to the staging root; stage the repository license there.
install -m 0644 "$script_dir/../../LICENSE" "$stage_root/LICENSE"

release_date="$(date --utc --date="@$source_date_epoch" +%F)"
python3 - "$recipe_root/com.crossplatformstitch.Stitcher.metainfo.xml" "$version" "$release_date" <<'PY'
import sys
import xml.etree.ElementTree as ET

path, version, release_date = sys.argv[1:]
tree = ET.parse(path)
root = tree.getroot()
releases = root.find("releases")
if releases is None:
    releases = ET.SubElement(root, "releases")
for child in list(releases):
    releases.remove(child)
ET.SubElement(releases, "release", {"version": version, "date": release_date})
ET.indent(tree, space="  ")
tree.write(path, encoding="utf-8", xml_declaration=True)
PY

cat > "$staged_bundle/BUILD-METADATA.txt" <<EOF
Product: Cross-Platform Stitch
Version: $version
Commit: $git_sha
Platform: linux-$architecture-flatpak
Source-Date-Epoch: $source_date_epoch
Flutter: $flutter_version
Privacy-Policy: https://github.com/fs10102020/stitcher/blob/main/PRIVACY.md
Checksum-Manifest: https://github.com/fs10102020/stitcher/releases/download/v$version/stitcher-$version-SHA256SUMS.txt
SBOM: https://github.com/fs10102020/stitcher/releases/download/v$version/stitcher-$version-sbom.cdx.json
Provenance: https://github.com/fs10102020/stitcher/releases/download/v$version/stitcher-$version-provenance.json
Runtime: org.gnome.Platform//$runtime_version
EOF
find "$stage_root" -exec touch -h --date="@$source_date_epoch" {} +

build_dir="$stage_root/build"
repository="$stage_root/repository"
state_dir="$stage_root/state"
SOURCE_DATE_EPOCH="$source_date_epoch" flatpak-builder \
  --arch="$architecture" \
  --default-branch=stable \
  --disable-cache \
  --disable-rofiles-fuse \
  --force-clean \
  --override-source-date-epoch="$source_date_epoch" \
  --collection-id="$app_id" \
  --repo="$repository" \
  --state-dir="$state_dir" \
  --subject="Cross-Platform Stitch $version" \
  "$build_dir" \
  "$recipe_root/com.crossplatformstitch.Stitcher.yml"

bundle_name="stitcher-${version}-linux-${architecture}.flatpak"
temporary_bundle="$output_dir/.${bundle_name}.tmp"
rm -f -- "$temporary_bundle"
flatpak build-bundle \
  --arch="$architecture" \
  --runtime-repo=https://dl.flathub.org/repo/flathub.flatpakrepo \
  "$repository" \
  "$temporary_bundle" \
  "$app_id" \
  stable
[[ -s "$temporary_bundle" ]] || { echo "flatpak build-bundle produced no payload." >&2; exit 1; }

verification_repository="$stage_root/verification-repository"
mkdir -p "$verification_repository"
ostree --repo="$verification_repository" init --mode=archive-z2
flatpak build-import-bundle "$verification_repository" "$temporary_bundle"
expected_ref="app/$app_id/$architecture/stable"
ostree --repo="$verification_repository" rev-parse "$expected_ref" >/dev/null
ostree --repo="$verification_repository" ls "$expected_ref" /files/bin/stitcher >/dev/null
ostree --repo="$verification_repository" ls "$expected_ref" /files/bin/stitch-cli >/dev/null
ostree --repo="$verification_repository" ls "$expected_ref" \
  /files/share/applications/com.crossplatformstitch.Stitcher.desktop >/dev/null

mv -f -- "$temporary_bundle" "$output_dir/$bundle_name"
printf '%s  %s\n' \
  "$(sha256sum "$output_dir/$bundle_name" | awk '{print $1}')" \
  "$bundle_name" > "$output_dir/$bundle_name.sha256"
echo "Created $output_dir/$bundle_name"
