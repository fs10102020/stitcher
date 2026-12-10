# Security Policy

Cross-Platform Stitch is designed for local processing. Full-resolution source
images and project documents stay on the device; Rust does not dereference
Android content URIs; and the product has no account, analytics, telemetry, or
cloud processing service. Platform adapters are security boundaries for file
paths, content URIs, permissions, temporary roots, sharing, and external media
tools.

## Supported State

The current worktree and the latest reviewed source are the supported security
target. The checked-in `0.1.0` version is not by itself evidence of a published
release; use the signed-tag and release records to identify distributed builds.
Unreleased development builds may contain changes that have not passed release
artifact verification.

## Reporting a Vulnerability

Use GitHub's private vulnerability reporting or security advisory flow when it
is enabled for the repository:

<https://github.com/fs10102020/stitcher/security/advisories/new>

This URL is the intended monitored intake path, but the GitHub repository
setting is external state and is not claimed as enabled by this file. The
checked-in [repository security baseline](.github/REPOSITORY_SECURITY_BASELINE.md)
records that activation is still required. Until the setting is enabled, use
an available private GitHub maintainer channel and do not put sensitive report
details in a public issue. No mailbox is invented here: this project has no
separately published security email address.

Do not disclose private source images, recordings, credentials, signing keys,
content URIs, exploit steps, or a working proof of concept in a public issue or
pull request. If private reporting is unavailable, contact the repository
maintainers through an available private GitHub channel before publishing
technical details and submit only a minimal public issue placeholder if needed.

Include:

- affected commit, tag, platform, and build type;
- a short impact description and whether data leaves the device;
- reproducible steps using synthetic or redacted input;
- logs with paths, tokens, personal data, and source content removed; and
- any proposed mitigation.

There is currently no separately published security email address or guaranteed
response-time commitment. The private GitHub route is preferred because it
keeps the report and attachments access-controlled once the repository setting
is enabled.

## In-Scope Risks

Report issues involving:

- path traversal or deletion outside an app-owned temporary/cache root;
- Android content-URI, MediaStore, SAF, share-intent, or permission mistakes;
- project-path resolution that can route Rust outside managed project storage;
- malformed project documents causing mutation, data loss, or unsafe recovery;
- archive/package traversal or release checksum/signature bypass;
- secret exposure in workflow logs or release artifacts;
- unsafe invocation, flag injection, or profile/temp-file isolation bugs for
  user-installed external tools (`ffmpeg`/`ffprobe`, `gst-launch-1.0` PipeWire
  + `xdg-desktop-portal` ScreenCast, Chromium CDP / Firefox WebDriver BiDi web
  capture, and `tesseract` OCR);
- opt-in desktop Cloud Sync or Plugin Catalog transport, authentication, or
  integrity flaws (non-HTTPS downgrade, HTTP redirect following, SSRF against
  loopback/private/link-local hosts, bearer-token persistence or log exposure,
  plugin digest/path-traversal/symlink escape);
- Android `MediaProjection` foreground-service lifecycle or permission bugs
  and iOS `PHPickerViewController` cache-confinement/symlink bugs;
- unintended network access or telemetry in a production package; and
- release-signing, tag-verification, or artifact-publication bypasses.

Issues that require a user to voluntarily share a file with another application
are still worth reporting, but the recipient application's behavior is outside
this project's control.

## Out of Scope

The following are not vulnerabilities in this application by themselves:

- an operating system, app store, file manager, or sharing recipient retaining
  a file after the user hands it off;
- a user-selected referenced desktop source moving or being deleted outside the
  app; or
- cache cleanup being best effort after process death when the documented
  retention and app-owned path boundaries hold.

## Maintainer Response

Maintainers should privately reproduce a report with synthetic fixtures, record
the affected commit and platform, and avoid copying user media into an issue or
CI artifact. A fix must include the narrowest regression test available and a
review of `PRIVACY.md`, release metadata, and package permissions when relevant.

For a signing or credential incident, follow the stop, revoke, rotate, new
dry-run, and new-tag procedure in [RELEASING.md](RELEASING.md). Do not attempt
to repair a compromised release by force-pushing or retargeting its tag.

## Security Review Checklist

Before merging security-sensitive changes, verify:

- all external paths and URIs are validated at the adapter boundary;
- deletion is restricted to the exact managed root and regular files;
- project schema rejection is non-mutating and follows the no-migration policy;
- generated bridge code matches the reviewed Rust exports;
- release workflows retain read-only default permissions, with elevated writes
  strictly scoped to the `attest` / evidence job (`id-token: write`,
  `attestations: write`) and the `publish` job (`contents: write`);
- third-party workflow actions remain pinned by full commit SHA;
- signing identities and certificate digests remain explicit and allowlisted;
- release assets are checksummed and structurally verified; and
- privacy and store-facing claims still match actual retention, permissions,
  optional external media backends, and sharing behavior.
