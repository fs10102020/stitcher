# Releasing

Releases are produced only by `.github/workflows/release.yml`. It has one
verification job, parallel Android/Linux/Windows builds, a separate evidence/
attestation job, and a publish job that requires every platform plus the exact
evidence dossier before re-verifying artifact bytes. Do not run packaging
scripts manually to publish a release and do not retarget an existing release
tag.

The current checked-in version is `0.1.0`. Version metadata alone is not a
release: the repository history must contain an annotated, GitHub-verified,
allowlisted signed tag and a completed publication workflow.

> **Platform scope in `release.yml`:** `.github/workflows/release.yml` builds,
> verifies, and publishes Android, Linux, and Windows packages. The iOS Runner
> target (`apps/stitcher/ios/`) and `packages/stitcher_ios` are scaffolded and
> statically validated by `checks.yml` (`stitcher_ios/test` and
> `packaging/tests/test_ios_target.py`), while signed macOS/iOS builds and App
> Store distribution remain outside `release.yml` until a macOS/Xcode signing
> lane is provisioned.

## Preflight

1. Update the Rust workspace, Flutter app/package metadata, distribution
   metadata, release notes, privacy text, and any store-facing description in
   one reviewed change.
2. Keep all checked-in package versions equal to the workspace version. Flutter
   uses `versionName+versionCode`; the requested release version is the
   semantic version name and the Android code must increase as required by the
   store.
3. Run the lightweight release checks from the repository root:

```bash
mkdir -p target/release-evidence
python3 packaging/verify_release_version.py --self-consistent
python3 packaging/validate_feature_contract.py
python3 packaging/validate_distribution.py 0.1.0
python3 packaging/validate_signing_policy.py --require-enrolled
python3 -m unittest discover -s packaging/tests -p 'test_*.py'
bash packaging/tests/verify_signed_tag_test.sh
python3 -m unittest discover -s fixtures -p 'test_*.py'
python3 packaging/generate_sbom.py \
  --output target/release-evidence/sbom.cdx.json \
  --commit-sha "$(git rev-parse HEAD)" \
  --source-date-epoch "$(git show --no-patch --format=%ct HEAD)" \
  --flutter-version 3.44.7
python3 packaging/generate_sbom.py --validate target/release-evidence/sbom.cdx.json
python3 packaging/probe_cargokit_offline.py \
  --output target/release-evidence/cargokit-offline-receipt.json
python3 packaging/run_store_validation.py \
  --output target/release-evidence/store-validation-receipt.json
python3 packaging/run_fdroid_restricted.py --check-only \
  --output target/release-evidence/fdroid-network-restricted-receipt.json
python3 packaging/validate_coverage.py
test -s apps/stitcher/android/app/gradle.lockfile
test -s apps/stitcher/rust_builder/cargokit/build_tool/runner_pubspec.lock
```

(`validate_coverage.py` validates the 9 fresh LCOV reports generated via the
coverage commands in [CONTRIBUTING.md](CONTRIBUTING.md).)

4. Run the bounded Rust, Flutter, adapter, widget, and host gates in
   [CONTRIBUTING.md](CONTRIBUTING.md). Do not use a timing baseline as a
   correctness substitute.
5. Complete the [privacy review](PRIVACY.md), review `CHANGELOG.md`, and check
   `packaging/store/STORE_ACCEPTANCE.md`. The stable policy URL is the GitHub
   `main` path recorded in `packaging/store/STORE_METADATA.json`; verify it is
   reachable before submission. Do not claim bundled FFmpeg, a passed hosted
   Windows UI journey, provider ownership, or another capability without the
   matching receipt.

## Dry Run

Use a manual workflow dispatch before the first production tag or after any
signing, packaging, toolchain, or metadata change. From a checkout with GitHub
Actions permission:

```bash
gh workflow run release.yml --ref main \
  -f dry_run=true \
  -f version=0.1.0
gh run list --workflow release.yml --limit 5
gh run watch RUN_ID --exit-status
```

The dry run checks the requested version, runs distribution validation, builds
Android APK/AAB files without production signing, builds Linux packages, and
builds Windows packages with a runner-generated ephemeral certificate. It
stages checksums, validates package structures and metadata, uploads immutable
workflow artifacts, generates the SBOM and commit-bound provenance, downloads
the platform and evidence artifacts in the publish job, and re-verifies them.
It does not create or publish a GitHub Release, skips the external provenance
attestation write, and does not use production Android keystore or Windows PFX
signing secrets.

Download and inspect the artifacts before accepting the dry run as evidence:

```bash
gh run download RUN_ID --dir /tmp/stitcher-dry-run
# Remove /tmp/stitcher-dry-run after inspection on RAM-backed tmpfs hosts.
```

The release artifact names and checksums are printed by the workflow. Retain
the downloaded release artifacts and logs if they are part of the release
record; workflow artifacts are configured for 30 days.

## Signed Tag Release

The tag path requires a direct annotated signed tag. The release workflow
checks the tag object through the GitHub API, checks GitHub's signature
verification result, checks the tag target SHA, and matches the signature
issuer fingerprint against `packaging/signing-keys/RELEASE_SIGNERS`. Only the
full issuer fingerprint is accepted; an email address or display name never
establishes release identity.

Before tagging, confirm that the exact commit has a successful Quality gates
run. The release workflow repeats this check for the tag SHA.

```bash
git status --short
git rev-parse HEAD
gh run list --workflow checks.yml --commit COMMIT_SHA --status success --limit 20
python3 packaging/verify_release_version.py 0.1.0
python3 packaging/validate_distribution.py 0.1.0
```

Create and verify the tag with the enrolled release signer. The signing
identity must match the allowlist entry, not merely a display name:

```bash
git tag -s v0.1.0 -m "Cross-Platform Stitch 0.1.0" COMMIT_SHA
git cat-file -t v0.1.0
git tag -v v0.1.0
git push origin v0.1.0
gh run watch RELEASE_RUN_ID --exit-status
```

The tag must be an annotated `tag` object pointing directly to `COMMIT_SHA`; a
lightweight tag, unsigned tag, unallowlisted signer, version mismatch, missing
Quality gates result, or any failed platform prevents publication.

The evidence job is the only job that requests OIDC and artifact-attestation
permissions. On a production tag it attests the combined checksum subjects
with the pinned GitHub provenance action. The publish job is draft-first and
idempotent: it downloads the exact Android, Linux, Windows, SBOM, provenance,
and manifest artifacts, verifies checksums and platform structures,
re-verifies signatures, checks remote bytes, and only then changes the GitHub
Release from draft to public. A retry must use the same tag and commit, never a
force-pushed replacement. A local checkout can verify the workflow contract but
cannot claim the hosted attestation until that job has actually run.

## Signing Secret Inventory

Store production values as protected GitHub Actions environment/repository
secrets. The names below are the names consumed by the workflow; values and
private keys must never be committed or printed.

| Secret | Required for | Purpose |
| --- | --- | --- |
| `ANDROID_RELEASE_KEYSTORE_BASE64` | Production Android | Base64-encoded release keystore |
| `ANDROID_RELEASE_KEYSTORE_PASSWORD` | Production Android | Keystore password |
| `ANDROID_RELEASE_KEY_ALIAS` | Production Android | Release key alias |
| `ANDROID_RELEASE_KEY_PASSWORD` | Production Android | Release key password |
| `ANDROID_RELEASE_CERT_SHA256` | Production Android | Expected APK signer certificate SHA-256 digest |
| `WINDOWS_SIGNING_PFX_BASE64` | Production Windows | Base64-encoded Authenticode/MSIX PFX |
| `WINDOWS_SIGNING_PFX_PASSWORD` | Production Windows | PFX password |
| `WINDOWS_PACKAGE_IDENTITY_NAME` | Production Windows | Reserved MSIX identity name |
| `WINDOWS_SIGNING_CERT_THUMBPRINT` | Production Windows | Expected 40-hex certificate thumbprint |
| `WINDOWS_PACKAGE_PUBLISHER_DISPLAY_NAME` | Optional Windows | Publisher display-name override; the certificate name is used when absent |
| `WINDOWS_SIGNING_TIMESTAMP_URL` | Optional Windows | HTTPS timestamp endpoint (non-HTTPS URLs are rejected); the workflow and signing scripts default to `https://timestamp.sectigo.com` when absent |

`GH_TOKEN` in the workflow is the GitHub-provided token, not a checked-in
secret. The tag signer private key is held by the maintainer or signing device;
only the enrolled full issuer fingerprint is recorded in
`packaging/signing-keys/RELEASE_SIGNERS`.

Dry runs deliberately use no production Android secret and generate an
ephemeral Windows certificate. An ephemeral signature is only a package smoke
signal, not a production trust identity.

## Revocation and Rotation

If a signing key, password, PFX, keystore, token, or signer identity may have
been exposed:

1. Stop the release workflow and disable the affected GitHub Actions secret or
   environment immediately.
2. Revoke or rotate the credential with its issuer or store. Deleting a GitHub
   secret alone does not revoke an Android, Windows, or PGP certificate.
3. For Android, replace the keystore/alias inputs and
   `ANDROID_RELEASE_CERT_SHA256`, then follow the relevant store upload-key or
   signing-key reset procedure before building again.
4. For Windows, revoke the affected certificate with its certificate
   authority, replace the PFX/password, and update the pinned thumbprint and
   publisher identity if the replacement requires it.
5. For tag signing, revoke the PGP key, remove the identity from
   `RELEASE_SIGNERS`, and enroll the replacement full issuer fingerprint.
   Existing tags are not repaired by moving the allowlist.
6. Run a new dry run, the static validation, and the full Quality gates run on
   a new commit before creating a new signed tag.

Do not reuse compromised signing material for a rollback. Preserve the
incident evidence privately and coordinate store or distribution revocation
with the affected provider.

## Rollback

If verification fails before publication, leave the workflow failed and fix the
source commit, metadata, or secret configuration. The publish job will not
publish a partial platform set. A failed dry run has no public release to
roll back.

If a public release contains a bad or compromised artifact:

- stop further distribution and revoke affected signing identities first;
- do not force-push or retarget the existing tag;
- use the repository/store controls to withdraw or annotate the affected
  release according to provider policy;
- direct users to the last verified release only after checking its checksums;
- prepare a corrective patch version, run a new dry run, and publish it under a
  new annotated signed tag; and
- record the incident and the corrective version in the changelog or release
  notes without exposing private signing or user data.

The workflow has no automatic rollback and does not silently replace public
release bytes. Its idempotent path accepts an already-public release only when
the remote asset names and bytes exactly match the verified local set.

## Release Privacy Review

Before publication, verify that the production package and distribution text
still match [PRIVACY.md](PRIVACY.md): offline-first core with no account, ads,
analytics, telemetry, mandatory cloud processing, or default app-operated
network service (optional desktop Tools web capture, cloud sync, and plugin
catalog remain disabled unless explicitly invoked or configured); only
documented media, foreground-only `MediaProjection`, iOS Photos, and filesystem
capabilities; 24-hour Android cache pruning is best effort; and original media
is never deleted automatically. Confirm that any new permission, cache,
temporary file, external process, share handoff, or store claim is documented
before the tag is created.
