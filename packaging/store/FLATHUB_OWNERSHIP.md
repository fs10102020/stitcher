# Flatpak application-ID ownership contract

The application ID is `com.crossplatformstitch.Stitcher`. The repository
controls the `fs10102020/stitcher` source and therefore controls the checked-in
manifest, desktop entry, icon, and AppStream metadata. That establishes source
intent only; it does not establish Flathub namespace ownership.

Before a submission, a maintainer must attach all of the following to the
release dossier:

1. the Flathub application-page or new-submission URL for
   `com.crossplatformstitch.Stitcher`;
2. the provider-side maintainer/namespace approval or accepted pull request;
3. the exact manifest commit and release artifact hash reviewed by two people;
4. the provider build result, sandbox permission report, and AppStream report.

Until those records exist, the release is `manifest-prepared-not-submitted`.
This file intentionally does not claim that a GitHub repository URL grants a
Flathub namespace.
