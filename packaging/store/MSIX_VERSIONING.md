# MSIX version and upgrade contract

The product version remains semantic `MAJOR.MINOR.PATCH[-stage[.N]]`. MSIX has
four unsigned 16-bit components, so the fourth component is deterministic:

| Product version | MSIX revision |
| --- | ---: |
| `X.Y.Z-alpha` or `-alpha.N` | `1 + N` |
| `X.Y.Z-beta` or `-beta.N` | `10001 + N` |
| `X.Y.Z-rc` or `-rc.N` | `20001 + N` |
| stable `X.Y.Z` | `65535` |

`N` is a decimal integer from `0` through `9999`; omitted `N` means `0`.
Other prerelease spellings are rejected for MSIX because hashing an arbitrary
suffix does not provide monotonic upgrade ordering. The first three MSIX
components are the semantic major, minor, and patch numbers and each release
must increase the complete four-component tuple.

`packaging/verify_msix_version.py` is the platform-independent reference
implementation. The Windows builder applies the same mapping, and its release
workflow invokes the reference check before building. The checked-in sequence
fixture covers alpha, beta, release-candidate, stable, and the next patch.

The local host can prove the mapping and ordering but cannot install a signed
MSIX. A Windows receipt must still install the previous package, upgrade to the
candidate, launch the candidate, and verify that the package identity and user
data survive the upgrade.
