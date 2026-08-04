#!/usr/bin/env bash
set -euo pipefail

: "${GITHUB_REF_NAME:?GITHUB_REF_NAME is required}"
: "${GITHUB_SHA:?GITHUB_SHA is required}"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"
: "${GH_TOKEN:?GH_TOKEN is required}"

if [[ "${GITHUB_REF_TYPE:-}" != "tag" ]]; then
  echo "Refusing a release build because the workflow ref is not a tag." >&2
  exit 1
fi

tag_ref="refs/tags/${GITHUB_REF_NAME}"
if [[ "$(git cat-file -t "${tag_ref}")" != "tag" ]]; then
  echo "Refusing lightweight tag ${GITHUB_REF_NAME}; an annotated signed tag is required." >&2
  exit 1
fi

tag_object_sha="$(git rev-parse "${tag_ref}")"
tag_commit_sha="$(git rev-parse "${tag_ref}^{commit}")"
if [[ "${tag_commit_sha}" != "${GITHUB_SHA}" ]]; then
  echo "The checked-out commit does not match the signed tag target." >&2
  exit 1
fi

verification="$(
  gh api "repos/${GITHUB_REPOSITORY}/git/tags/${tag_object_sha}" \
    --jq '[.verification.verified, .verification.reason, .object.type, .object.sha] | @tsv'
)"
IFS=$'\t' read -r verified reason object_type object_sha <<< "${verification}"

if [[ "${verified}" != "true" || "${reason}" != "valid" ]]; then
  echo "GitHub did not validate the tag signature (verified=${verified}, reason=${reason})." >&2
  exit 1
fi

if [[ "${object_type}" != "commit" || "${object_sha}" != "${GITHUB_SHA}" ]]; then
  echo "The signed tag must point directly at the checked-out commit." >&2
  exit 1
fi

# The signature must come from an authorized release manager, not merely from
# any key GitHub recognizes. The allowlist names GitHub users whose verified
# PGP keys may sign release tags.
signer_login="$(
  gh api "repos/${GITHUB_REPOSITORY}/git/tags/${tag_object_sha}" \
    --jq '.verification.signer.login // empty'
)"
if [[ -z "${signer_login}" ]]; then
  echo "GitHub could not identify the tag signer." >&2
  exit 1
fi
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
allowlist="${script_dir}/signing-keys/RELEASE_SIGNERS"
if ! grep --quiet --extended-regexp "^${signer_login}$" "${allowlist}"; then
  echo "Tag signer ${signer_login} is not on the release signer allowlist (${allowlist})." >&2
  exit 1
fi

echo "Verified signed annotated tag ${GITHUB_REF_NAME} at ${GITHUB_SHA} by ${signer_login}."
