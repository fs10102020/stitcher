#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" -ne 4 ]]; then
  echo "usage: publish_github_release.sh REPOSITORY TAG COMMIT_SHA ASSET_DIRECTORY" >&2
  exit 2
fi

repository="$1"
tag="$2"
commit_sha="$3"
asset_directory="$4"

[[ "$repository" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "Invalid repository." >&2; exit 2; }
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$ ]] || { echo "Invalid release tag." >&2; exit 2; }
[[ "$commit_sha" =~ ^[0-9a-f]{40}$ ]] || { echo "Invalid commit SHA." >&2; exit 2; }
[[ -d "$asset_directory" ]] || { echo "Asset directory does not exist: $asset_directory" >&2; exit 2; }
: "${GH_TOKEN:?GH_TOKEN is required}"
: "${FLUTTER_VERSION:?FLUTTER_VERSION is required}"

version="${tag#v}"
source_date_epoch="$(git show --no-patch --format=%ct "${commit_sha}")"
[[ "${source_date_epoch}" =~ ^[0-9]+$ ]] || {
  echo "Could not resolve the release source date epoch." >&2
  exit 1
}
metadata_args=(
  --commit-sha "${commit_sha}"
  --source-date-epoch "${source_date_epoch}"
  --flutter-version "${FLUTTER_VERSION}"
)
python3 packaging/verify_release_assets.py "$asset_directory" "$version" "${metadata_args[@]}"

temporary_root="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/stitcher-publish.XXXXXX")"
cleanup() {
  rm -rf -- "$temporary_root"
}
trap cleanup EXIT
release_state="$temporary_root/release.json"
remote_assets="$temporary_root/remote-assets"

load_release() {
  local pages="$temporary_root/release-pages.json"
  local matches
  if ! gh api --paginate --slurp \
    "repos/${repository}/releases?per_page=100" > "$pages"; then
    return 2
  fi
  matches="$(jq --arg tag "$tag" '[.[][] | select(.tag_name == $tag)] | length' "$pages")"
  if [[ "$matches" == "0" ]]; then
    return 1
  fi
  if [[ "$matches" != "1" ]]; then
    echo "Repository contains more than one release for ${tag}." >&2
    return 2
  fi
  jq --arg tag "$tag" '
    [.[][] | select(.tag_name == $tag)][0]
    | {
        assets: .assets,
        isDraft: .draft,
        isImmutable: .immutable,
        tagName: .tag_name,
        targetCommitish: .target_commitish
      }
  ' "$pages" > "$release_state"
}

verify_asset_names() {
  find "$asset_directory" -maxdepth 1 -type f -printf '%f\n' | LC_ALL=C sort > "$temporary_root/expected-names"
  jq -r '.assets[].name' "$release_state" | LC_ALL=C sort > "$temporary_root/remote-names"
  if ! cmp --silent "$temporary_root/expected-names" "$temporary_root/remote-names"; then
    echo "GitHub Release asset names do not exactly match the verified local set." >&2
    diff --unified "$temporary_root/expected-names" "$temporary_root/remote-names" || true
    exit 1
  fi
}

verify_remote_bytes() {
  mkdir -p "$remote_assets"
  while IFS= read -r name; do
    asset_id="$(jq -r --arg name "$name" '.assets[] | select(.name == $name) | .id' "$release_state")"
    [[ "$asset_id" =~ ^[0-9]+$ ]] || {
      echo "Could not resolve the GitHub asset id for: $name" >&2
      exit 1
    }
    gh api \
      --header "Accept: application/octet-stream" \
      "repos/${repository}/releases/assets/${asset_id}" \
      > "$remote_assets/$name"
    cmp --silent "$asset_directory/$name" "$remote_assets/$name" || {
      echo "Downloaded GitHub Release asset differs from the verified local asset: $name" >&2
      exit 1
    }
  done < "$temporary_root/expected-names"
  python3 packaging/verify_release_assets.py "$remote_assets" "$version" "${metadata_args[@]}"
}

if load_release; then
  [[ "$(jq -r '.tagName' "$release_state")" == "$tag" ]] || {
    echo "Existing GitHub Release has the wrong tag." >&2
    exit 1
  }
  if [[ "$(jq -r '.isDraft' "$release_state")" == "false" ]]; then
    verify_asset_names
    verify_remote_bytes
    echo "GitHub Release $tag is already published with the exact verified asset set."
    exit 0
  fi
else
  load_status=$?
  if [[ "$load_status" -ne 1 ]]; then
    echo "Could not safely determine whether ${tag} already has a release." >&2
    exit "$load_status"
  fi
  create_options=(
    "$tag"
    --repo "$repository"
    --draft
    --verify-tag
    --target "$commit_sha"
    --title "Cross-Platform Stitch $version"
    --generate-notes
  )
  if [[ "$version" == *-* ]]; then
    create_options+=(--prerelease)
  fi
  gh release create "${create_options[@]}"
  load_release
  [[ "$(jq -r '.isDraft' "$release_state")" == "true" ]] || {
    echo "New release was not created as a draft." >&2
    exit 1
  }
fi

# Draft releases are mutable by design. Upload every expected asset, then verify
# the remote bytes before the single state change that makes the release public.
gh release upload "$tag" --repo "$repository" "$asset_directory"/* --clobber
load_release
[[ "$(jq -r '.isDraft' "$release_state")" == "true" ]] || {
  echo "Refusing to continue because the release became public before verification." >&2
  exit 1
}
verify_asset_names
verify_remote_bytes

gh release edit "$tag" --repo "$repository" --draft=false
echo "Published GitHub Release $tag after verifying every platform asset."
