#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" -ne 6 ]]; then
  echo "usage: package_bundle.sh BUNDLE_DIR CLI_PATH OUTPUT_DIR VERSION ARCH SOURCE_DATE_EPOCH" >&2
  exit 2
fi

bundle_dir="$1"
cli_path="$2"
output_dir="$3"
version="$4"
architecture="$5"
source_date_epoch="$6"

if [[ ! "${version}" =~ ^[0-9A-Za-z][0-9A-Za-z._+-]*$ ]]; then
  echo "Unsafe package version: ${version}" >&2
  exit 2
fi
if [[ ! "${architecture}" =~ ^[0-9A-Za-z_-]+$ ]]; then
  echo "Unsafe package architecture: ${architecture}" >&2
  exit 2
fi
if [[ ! "${source_date_epoch}" =~ ^[0-9]+$ ]]; then
  echo "SOURCE_DATE_EPOCH must be an integer." >&2
  exit 2
fi
if [[ ! -x "${bundle_dir}/stitcher" || ! -d "${bundle_dir}/data" || ! -d "${bundle_dir}/lib" ]]; then
  echo "The Flutter Linux bundle is incomplete: ${bundle_dir}" >&2
  exit 1
fi
if [[ ! -x "${cli_path}" ]]; then
  echo "The release CLI is missing or not executable: ${cli_path}" >&2
  exit 1
fi
if ! command -v file >/dev/null 2>&1; then
  echo "The Linux package gate requires the file utility to reject debug-weighted CLI artifacts." >&2
  exit 1
fi
cli_description="$(file -b "${cli_path}")"
if [[ "${cli_description}" == *"with debug_info"* ]]; then
  echo "The release CLI contains debug information; pass target/release/stitch-cli." >&2
  exit 1
fi

: "${STITCHER_GIT_SHA:?STITCHER_GIT_SHA is required}"
: "${STITCHER_FLUTTER_VERSION:?STITCHER_FLUTTER_VERSION is required}"

stage_root="$(mktemp -d "${TMPDIR:-/tmp}/stitcher-package.XXXXXX")"
cleanup() {
  rm -rf -- "${stage_root}"
}
trap cleanup EXIT

package_root="${stage_root}/CrossPlatformStitch"
mkdir -p "${package_root}" "${output_dir}"
cp -a -- "${bundle_dir}/." "${package_root}/"
install -m 0755 -- "${cli_path}" "${package_root}/stitch-cli"
install -m 0644 -- "$(dirname "${BASH_SOURCE[0]}")/../../LICENSE" "${package_root}/LICENSE"

cat > "${package_root}/BUILD-METADATA.txt" <<EOF
Product: Cross-Platform Stitch
Version: ${version}
Commit: ${STITCHER_GIT_SHA}
Platform: linux-${architecture}
Source-Date-Epoch: ${source_date_epoch}
Flutter: ${STITCHER_FLUTTER_VERSION}
Privacy-Policy: https://github.com/fs10102020/stitcher/blob/main/PRIVACY.md
Checksum-Manifest: https://github.com/fs10102020/stitcher/releases/download/v${version}/stitcher-${version}-SHA256SUMS.txt
SBOM: https://github.com/fs10102020/stitcher/releases/download/v${version}/stitcher-${version}-sbom.cdx.json
Provenance: https://github.com/fs10102020/stitcher/releases/download/v${version}/stitcher-${version}-provenance.json
EOF

find "${package_root}" -exec touch -h --date="@${source_date_epoch}" {} +

archive_name="stitcher-${version}-linux-${architecture}.tar.xz"
archive_path="${output_dir}/${archive_name}"
temporary_archive="${output_dir}/.${archive_name}.tmp"
rm -f -- "${temporary_archive}"

LC_ALL=C tar \
  --sort=name \
  --format=posix \
  --pax-option=delete=atime,delete=ctime \
  --owner=0 \
  --group=0 \
  --numeric-owner \
  --mtime="@${source_date_epoch}" \
  --use-compress-program="xz -6 --threads=1" \
  --directory="${stage_root}" \
  --create \
  --file="${temporary_archive}" \
  CrossPlatformStitch

mv -f -- "${temporary_archive}" "${archive_path}"
archive_hash="$(sha256sum "${archive_path}" | awk '{print $1}')"
printf '%s  %s\n' "${archive_hash}" "${archive_name}" > "${archive_path}.sha256"

tar --list --xz --file="${archive_path}" > /dev/null
echo "Created ${archive_path}"
