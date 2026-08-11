#!/usr/bin/env bash
set -euo pipefail

if (( $# > 1 )); then
  echo "usage: verify_signed_tag.sh [ALLOWLIST]" >&2
  exit 2
fi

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

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
allowlist="${1:-${script_dir}/signing-keys/RELEASE_SIGNERS}"
if [[ ! -r "${allowlist}" ]]; then
  echo "Release signer allowlist is not readable: ${allowlist}" >&2
  exit 1
fi

# The REST tag response has no `verification.signer` field. GitHub does expose
# the signed tagger email, and the signature packet may carry the full issuer
# fingerprint. Either exact, independently enrolled value is a valid release
# identity; neither is inferred from an unsupported REST field.
tag_json="$(mktemp "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/stitcher-tag.XXXXXX.json")"
cleanup() {
  rm -f -- "${tag_json}" "${tag_json}.signature"
}
trap cleanup EXIT
if ! gh api "repos/${GITHUB_REPOSITORY}/git/tags/${tag_object_sha}" > "${tag_json}"; then
  echo "Could not retrieve the verified GitHub tag object." >&2
  exit 1
fi

verified="$(jq -r '.verification.verified // false' "${tag_json}")"
reason="$(jq -r '.verification.reason // empty' "${tag_json}")"
object_type="$(jq -r '.object.type // empty' "${tag_json}")"
object_sha="$(jq -r '.object.sha // empty' "${tag_json}")"
if [[ "${verified}" != "true" || "${reason}" != "valid" ]]; then
  echo "GitHub did not validate the tag signature (verified=${verified}, reason=${reason})." >&2
  exit 1
fi

if [[ "${object_type}" != "commit" || "${object_sha}" != "${GITHUB_SHA}" ]]; then
  echo "The signed tag must point directly at the checked-out commit." >&2
  exit 1
fi

tagger_email="$(jq -r '.tagger.email // empty' "${tag_json}")"
signature="$(jq -r '.verification.signature // empty' "${tag_json}")"
if [[ -z "${tagger_email}" && -z "${signature}" ]]; then
  echo "GitHub returned no signed tag identity." >&2
  exit 1
fi

tagger_email="${tagger_email,,}"
signature_fingerprint=""
allowlist_has_entry=false
allowlist_needs_fingerprint=false
matched_email=false
while IFS= read -r line || [[ -n "${line}" ]]; do
  line="${line%%#*}"
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [[ -z "${line}" ]] && continue
  allowlist_has_entry=true
  case "${line}" in
    email:*)
      expected_email="${line#email:}"
      [[ "${expected_email}" =~ ^[^[:space:]@]+@[^[:space:]@]+$ ]] || {
        echo "Invalid email entry in release signer allowlist: ${line}" >&2
        exit 1
      }
      if [[ "${tagger_email}" == "${expected_email,,}" ]]; then
        matched_email=true
      fi
      ;;
    fingerprint:*)
      allowlist_needs_fingerprint=true
      expected_fingerprint="${line#fingerprint:}"
      expected_fingerprint="${expected_fingerprint//[[:space:]]/}"
      [[ "${expected_fingerprint}" =~ ^[0-9A-Fa-f]{40}([0-9A-Fa-f]{24})?$ ]] || {
        echo "Invalid fingerprint entry in release signer allowlist: ${line}" >&2
        exit 1
      }
      ;;
    *)
      echo "Release signer entries must use email: or fingerprint: prefixes: ${line}" >&2
      exit 1
      ;;
  esac
done < "${allowlist}"

if [[ "${allowlist_has_entry}" != true ]]; then
  echo "Release signer allowlist contains no entries: ${allowlist}" >&2
  exit 1
fi

if [[ "${matched_email}" == true ]]; then
  echo "Verified signed annotated tag ${GITHUB_REF_NAME} at ${GITHUB_SHA} by allowlisted email ${tagger_email}."
  exit 0
fi

if [[ "${allowlist_needs_fingerprint}" == true ]]; then
  if [[ -z "${signature}" ]]; then
    echo "Fingerprint allowlist entries require a GitHub signature payload." >&2
    exit 1
  fi
  printf '%s\n' "${signature}" > "${tag_json}.signature"
  packet_output="$(gpg --batch --no-options --list-packets "${tag_json}.signature" 2>&1 || true)"
  while IFS= read -r packet_line; do
    if [[ "${packet_line}" =~ issuer[[:space:]]fpr[[:space:]]v[45][[:space:]]([0-9A-Fa-f]{40}|[0-9A-Fa-f]{64}) ]]; then
      signature_fingerprint="${BASH_REMATCH[1]^^}"
      break
    fi
  done <<< "${packet_output}"
  if [[ -z "${signature_fingerprint}" ]]; then
    echo "The GitHub signature did not expose an allowlistable full fingerprint." >&2
    exit 1
  fi
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ "${line}" == fingerprint:* ]] || continue
    expected_fingerprint="${line#fingerprint:}"
    expected_fingerprint="${expected_fingerprint//[[:space:]]/}"
    if [[ "${signature_fingerprint}" == "${expected_fingerprint^^}" ]]; then
      echo "Verified signed annotated tag ${GITHUB_REF_NAME} at ${GITHUB_SHA} by fingerprint ${signature_fingerprint}."
      exit 0
    fi
  done < "${allowlist}"
fi

echo "The signed tagger email or issuer fingerprint is not on the release signer allowlist (${allowlist})." >&2
exit 1
