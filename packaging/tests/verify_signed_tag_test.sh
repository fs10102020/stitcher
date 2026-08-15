#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
script="${root}/packaging/verify_signed_tag.sh"
temporary="$(mktemp -d "${TMPDIR:-/tmp}/stitcher-tag-test.XXXXXX")"
trap 'rm -rf -- "${temporary}"' EXIT

mkdir -p "${temporary}/bin"
printf '%s\n' '#!/usr/bin/env bash' \
  'set -euo pipefail' \
  'case "${1:-}" in' \
  '  cat-file) [[ "${TAG_MODE:-annotated}" == lightweight ]] && printf "commit\\n" || printf "tag\\n" ;;' \
  '  rev-parse) [[ "${2:-}" == *"^{commit}" ]] && printf "%s\\n" "${TAG_COMMIT_SHA:-${GITHUB_SHA}}" || printf "tag-object\\n" ;;' \
  '  *) exit 2 ;;' \
  'esac' > "${temporary}/bin/git"
chmod 0755 "${temporary}/bin/git"

printf '%s\n' '#!/usr/bin/env bash' \
  'set -euo pipefail' \
  '[[ "${1:-}" == api ]] || exit 2' \
  'printf '\''{"verification":{"verified":%s,"reason":"%s","signature":"%s"},"object":{"type":"commit","sha":"%s"},"tagger":{"email":"%s"}}\n'\'' "${TAG_VERIFIED:-true}" "${TAG_REASON:-valid}" "${TAG_SIGNATURE:-}" "${GITHUB_SHA}" "${TAG_EMAIL:-release@example.test}"' > "${temporary}/bin/gh"
chmod 0755 "${temporary}/bin/gh"

printf '%s\n' '#!/usr/bin/env bash' \
  'set -euo pipefail' \
  'printf '\''gpg: issuer fpr v4 0123456789ABCDEF0123456789ABCDEF01234567\n'\''' > "${temporary}/bin/gpg"
chmod 0755 "${temporary}/bin/gpg"

export PATH="${temporary}/bin:${PATH}"
export GITHUB_REF_NAME="v9.8.7"
export GITHUB_REF_TYPE="tag"
export GITHUB_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
export GITHUB_REPOSITORY="example/stitcher"
export GH_TOKEN="test-token"

allowlist="${temporary}/allowlist"
printf '%s\n' 'fingerprint:0123456789abcdef0123456789abcdef01234567' > "${allowlist}"
TAG_EMAIL="other@example.test" TAG_SIGNATURE="test-signature" "${script}" "${allowlist}" >/dev/null

if TAG_EMAIL="other@example.test" TAG_SIGNATURE="" "${script}" "${allowlist}" >/dev/null 2>&1; then
  printf '%s\n' 'expected a signed tag without a signature payload to fail' >&2
  exit 1
fi

if TAG_EMAIL="other@example.test" TAG_SIGNATURE="test-signature" TAG_VERIFIED=false "${script}" "${allowlist}" >/dev/null 2>&1; then
  printf '%s\n' 'expected a GitHub-unverified tag to fail' >&2
  exit 1
fi

printf '%s\n' 'email:other@example.test' > "${allowlist}"
if TAG_EMAIL="release@example.test" TAG_SIGNATURE="test-signature" "${script}" "${allowlist}" >/dev/null 2>&1; then
  printf '%s\n' 'expected an email-only signer allowlist to fail' >&2
  exit 1
fi

printf '%s\n' 'status: pending' > "${allowlist}"
if TAG_EMAIL="release@example.test" TAG_SIGNATURE="test-signature" "${script}" "${allowlist}" >/dev/null 2>&1; then
  printf '%s\n' 'expected pending signer enrollment to fail' >&2
  exit 1
fi

printf '%s\n' 'fingerprint:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' > "${allowlist}"
if TAG_EMAIL="release@example.test" TAG_SIGNATURE="test-signature" "${script}" "${allowlist}" >/dev/null 2>&1; then
  printf '%s\n' 'expected an unallowlisted issuer fingerprint to fail' >&2
  exit 1
fi

if TAG_MODE=lightweight TAG_EMAIL="release@example.test" TAG_SIGNATURE="test-signature" "${script}" "${allowlist}" >/dev/null 2>&1; then
  printf '%s\n' 'expected a lightweight tag to fail' >&2
  exit 1
fi

printf '%s\n' 'fingerprint:0123456789abcdef0123456789abcdef01234567' > "${allowlist}"
if TAG_COMMIT_SHA="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" \
  TAG_EMAIL="release@example.test" TAG_SIGNATURE="test-signature" "${script}" "${allowlist}" >/dev/null 2>&1; then
  printf '%s\n' 'expected a tag target SHA mismatch to fail' >&2
  exit 1
fi

printf '%s\n' 'signed tag verification shell tests passed'
