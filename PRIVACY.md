# Cross-Platform Stitch Privacy

Cross-Platform Stitch is a local-first image-processing application. Core
stitching, editing, annotation, and export require no account and the product
has no advertising, analytics, telemetry, tracking pixels, mandatory cloud
image-processing service, or default app-operated network service.

This policy describes the current implementation. It is reviewed with every
release and whenever storage, permissions, sharing, recording import, optional
Tools services, or distribution metadata changes.

## Data the App Handles

The app handles content you select or make available to it, including:

- screenshots and other PNG/JPEG/WebP images (plus bounded AVIF/HEIF content
  probing or platform-native decoding where available);
- screen recordings and optional local live captures selected for frame staging;
- project documents, source metadata, joins, crops, annotations, and exports;
- watched-folder paths and application-index settings;
- opaque platform references needed for a platform action such as sharing or
  offering original-media cleanup; and
- user-initiated desktop Tools inputs when an optional backend is available or
  explicitly configured (HTTP/HTTPS URLs for local Chromium CDP or Firefox
  WebDriver BiDi web-page capture, images passed to user-installed `tesseract`
  for local OCR, and project/plugin transfers if an authenticated HTTPS
  endpoint is configured); and
- on iOS, images you explicitly select through `PHPickerViewController`
  (`NSPhotoLibraryUsageDescription`), copied serially (with EXIF-aware PNG
  transcoding for HEIC/HEIF where needed) into app-owned cache before local
  Rust ingestion.

Full-resolution image processing happens locally in the Rust engine. Flutter
receives paths to bounded previews and portable metadata, not full-resolution
pixel buffers. Android content URIs and iOS Photos picker providers are
resolved by their platform adapters before Rust processing; Rust never
dereferences them. Desktop video import, live capture, web capture, and OCR
invoke user-installed external tools (`ffmpeg`, `ffprobe`, `gst-launch-1.0`
with `pipewiresrc` via `xdg-desktop-portal` on Wayland, Chromium-family
browsers or Firefox, `tesseract`) only when available and explicitly invoked;
none of those third-party binaries are bundled with the app.

Android screenshot discovery is foreground-only and uses MediaStore after the
relevant media permission or user-selected access has been granted. Android
live screen capture declares `FOREGROUND_SERVICE` and
`FOREGROUND_SERVICE_MEDIA_PROJECTION` strictly for an active, user-consented
`MediaProjection` recording session with an ongoing low-importance
notification; it records video locally to app cache without audio
(`RECORD_AUDIO` is not requested) and runs no background capture or network
service. Desktop
discovery and watched folders use locations exposed by the operating system or
folders you explicitly choose. A watched-folder path is stored in the local
application index; watching is not a background cloud service.

## Network Use

Core offline product features (import, discovery, stitching, seam editing,
annotation, local OCR, and export) do not upload projects, source images,
recordings, exports, usage data, or diagnostics and do not require a network
connection. The production Android package does not request the broad
`INTERNET` permission.

Optional desktop Tools capabilities can perform user-initiated network requests
only when explicitly invoked or configured:

- **Web-page capture (desktop):** launches a user-installed Chromium-family
  browser (CDP) or Firefox (W3C WebDriver BiDi) in an isolated temporary
  profile to render the specific HTTP/HTTPS URL entered by the user.
- **Project cloud sync (desktop, opt-in):** disabled by default (not wired to
  any default endpoint). When explicitly configured at runtime in Tools with a
  user-supplied HTTPS endpoint and bearer token, streams project files
  (excluding disposable `previews/`, `exports/`, and temporary files) with
  SHA-256 verification, redirect blocking, and private/loopback/link-local SSRF
  checks to and from that configured server. Only the non-secret HTTPS endpoint
  URL may be remembered in local settings; bearer tokens stay strictly in memory
  for the active session and are never persisted to disk, `project.json`, or
  logs.
- **Plugin catalog (desktop, opt-in):** disabled by default (not wired to any
  default catalog). When explicitly configured at runtime in Tools with an
  HTTPS catalog index URL and session-only bearer token, downloads
  digest-verified artifacts (with redirect blocking and SSRF checks) only after
  explicit user permission review into an isolated plugin directory; locally
  installed plugins can be listed and uninstalled offline without configuring a
  remote catalog.

Operating-system package managers, app stores, HTTPS timestamp services used
during a Windows release build, and external applications you choose for sharing
have their own network behavior and privacy policies; those are not app data
services.

## Local Storage and Retention

| Data | Location and retention |
| --- | --- |
| Managed project sources, `project.json`, recovery copy, analysis, previews, and project exports | App-managed project storage until you delete the project or remove the files yourself. Managed source copies are not automatically deleted after export. |
| Referenced desktop sources | The user-selected original path. Deleting a project does not delete the referenced original file. |
| Recent projects, settings, watched folders, and export presets | The disposable local Drift application index until removed or reset. An index recovery rebuild can quarantine this index; it does not delete portable project directories. |
| Desktop clipboard, recording frames, and Tools capture/OCR staging | An app-owned operating-system temporary directory. Selected temporary inputs are copied into a durable project before cleanup; Tools temporary capture/web-capture/OCR files and isolated browser profiles are cleaned up on replace, route disposal, or failure on a best-effort basis. The current desktop adapter has no periodic 24-hour janitor. |
| Android normalized imports and staged recording frames | Android app cache (`cache/normalized/`, `cache/live-captures/`, `cache/stitcher_exports/`, `cache/file_picker/`). Successful handoff or explicit removal requests cleanup; on app attach, the adapter attempts to delete files older than 24 hours while protecting pending shared-image entries. Process death can leave files until that cleanup runs. |
| Android outbound share files and sliced-export staging | Android app cache. The adapter attempts to remove entries older than 24 hours and removes completed staging when the platform handoff succeeds. Cleanup is best effort and the operating system may clear cache earlier. |
| iOS Photos picker copies and managed projects | Temporary `PHPickerViewController` copies live under app cache (`Caches/stitcher/photos/`) and are deleted on release (bounded to app cache, skipping symlinks). Managed iOS projects (`project.json`, sources, previews) and the disposable Drift index live in app-managed local storage (always managed copies, never external Photos URIs). |
| Desktop exports | The user-selected destination. The app does not claim ownership of that file and does not periodically delete it. |
| Android exports | A durable MediaStore or user-selected SAF destination after finalization. The temporary engine output is deleted on a best-effort basis after the durable handoff. |

The Android shared-image queue is persisted locally until the project and its
analysis are durable. Acknowledging that queue does not delete the original
MediaStore item; it only permits cleanup of the app-owned normalized copy.
Temporary cleanup is path-bounded to app-owned roots and does not delete
arbitrary user files.

Android project files are excluded from cloud backup and device-to-device
transfer by the checked-in backup rules. Desktop projects are not synchronized
automatically by the app (optional cloud sync is disabled by default unless the
user explicitly configures a server endpoint and token). Users who copy or sync
a project directory themselves are responsible for the destination's storage and
backup policy.

## Deletion

Deleting a project through the app removes its managed project directory and
the corresponding disposable index entry. It does not delete referenced
desktop originals, MediaStore originals, or exports already written to a
user-owned destination. Removing an index entry is not a substitute for
deleting a portable project directory outside the project-delete action.

Original-media cleanup is a separate action offered only after durable export.
The current Android adapter accepts item-level MediaStore references and asks
the operating system to move them to trash with user confirmation. Desktop
referenced files are not deleted by this action. No original source is removed
merely because it was imported or stitched.

## Sharing

When you invoke Share, Open, or Reveal, the app hands the selected export or
reference to the operating system or another application you choose. The
recipient's privacy practices apply after that handoff. Android sharing may
create a short-lived app-cache copy so a content URI can be granted safely;
that copy is subject to the outbound cache cleanup described above.

## Store-Facing Wording

Accurate distribution wording is: "Core stitching, editing, and export process
selected screenshots and recording frames locally on your device; no account,
ads, analytics, telemetry, or mandatory cloud processing." It is also accurate
to state that Android live screen capture uses a foreground-only
`MediaProjection` session without audio when explicitly initiated by the user,
Android uses its system media decoder, and desktop recording import and
optional Tools features require user-installed external tools (`ffmpeg`/
`ffprobe`, PipeWire/GStreamer, Chromium or Firefox, `tesseract`) or explicit
user-configured HTTPS endpoints when invoked.

Store and release notes must not claim that FFmpeg is bundled, that temporary
files disappear synchronously after every process death, that original media
is deleted automatically, or that a Windows end-to-end journey has passed
without hosted evidence. A store description must not imply that an export is
cloud-backed or that
unsupported platforms have the Android or desktop adapter capabilities.

## Changes

Material changes to this policy are recorded with the source release that
introduces them. The offline-only, no-account, no-ads, and no-telemetry
promises are product requirements, not optional settings.
