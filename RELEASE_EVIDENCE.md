# Release Evidence Ledger

This ledger is completed for one immutable release-candidate SHA. `TBD` means
the evidence does not exist yet; it must not be replaced with an assertion.

## Candidate

| Field | Value |
| --- | --- |
| Version | TBD |
| Candidate commit SHA | TBD |
| Quality gates run | TBD |
| Quality gates URL | TBD |
| Dry-run URL | TBD |
| Release workflow URL | TBD |
| Flutter version | `3.44.7` |
| Rust toolchain | `rust-toolchain.toml` |

## Platform Evidence

| Platform | Journey or install evidence | Artifact hashes | Signer identity |
| --- | --- | --- | --- |
| Android APK | TBD | TBD | Pinned digest: TBD |
| Android AAB | TBD | TBD | Pinned digest: TBD |
| Linux AppImage | TBD | TBD | TBD |
| Linux Flatpak | TBD | TBD | TBD |
| Linux AUR | TBD | TBD | N/A |
| Windows installer | TBD | TBD | Pinned thumbprint: TBD |
| Windows MSIX | TBD | TBD | Pinned thumbprint: TBD |

## Required Checks

- [ ] Source SHA, version, package identity, architecture, and source epoch agree.
- [ ] Downloaded artifacts were rehashed and reverified from the exact candidate SHA.
- [ ] APK and AAB signer certificates match the pinned digest.
- [ ] Installer and MSIX signatures match the pinned thumbprint.
- [ ] Native install and smoke journeys passed for every advertised package.
- [ ] SBOM, licenses, attestations, and signed checksum provenance were attached.

## Open Exceptions

- No hosted Quality gates run currently validates the `audit/remediation` work.
- No signed release candidate, tag, or published release exists.
- Windows runner and Android release-signing evidence remain pending.
- Local Android API 34 permission-denial and full MediaStore/project/export/
  reopen/share-intent journeys passed at `d3f47e5`; this is source-level
  evidence, not signed-artifact or hosted final-SHA evidence.
