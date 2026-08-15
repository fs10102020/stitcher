# Repository security baseline

This file is the checked-in policy receipt for settings that GitHub stores
outside the worktree. YAML and CODEOWNERS are necessary controls, not proof
that the repository settings have been enabled.

## Required GitHub settings before a production tag

- [ ] `main` is protected: pull requests are required, at least one approval
      is required, stale approvals are dismissed on new commits, force-pushes
      and branch deletion are disabled, and the `Quality gates` check is
      required.
- [ ] `.github/CODEOWNERS` review is required for workflow, packaging,
      security, privacy, and signing-key changes.
- [ ] `android-signing`, `windows-signing`, and `release-publish` environments
      exist, require named-owner approval, and allow deployments only from
      `v*` tags. No environment contains a wildcard or unreviewed actor.
- [ ] GitHub private vulnerability reporting/security advisories are enabled
      for `fs10102020/stitcher`; the URL in `SECURITY.md` opens a private
      report form rather than a public issue form.
- [ ] The exact release signer fingerprint(s) have been enrolled in
      `packaging/signing-keys/RELEASE_SIGNERS`. Email-only enrollment is
      forbidden.

## Local proof and external gap

`packaging/validate_signing_policy.py` validates the fingerprint-only format.
It accepts `status: pending` for an unreleased checkout, but
`--require-enrolled` fails and the production release workflow calls that mode.
This prevents a comment, a GitHub display name, or an email address from being
mistaken for a cryptographic identity. A maintainer must complete the checked
boxes through GitHub's repository settings and enroll a real fingerprint before
the release evidence ledger can be closed.
