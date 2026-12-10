# Android media host contract

The Android host exposes StandardMethodCodec channel
`com.crossplatformstitch/media`. The current `contractVersion` is `2`.
Full-resolution image bytes never cross this channel. Imports return an
app-cache `localPath`; `originalReference` remains an opaque Android-only
reference for supported source-management actions.

## Dart to Android

| Method | Arguments | Success result |
| --- | --- | --- |
| `getCapabilities` | none | Capability map documented below |
| `getIntegrationTestState` | Debuggable builds only: `{token, operation: "contract"|"sharedQueue"|"mediaStore"|"memory", uri?, workload?, phase?, sampleIndex?}` | Read-only API-34 journey metadata. `memory` requires bounded strings (maximum 64 characters) and a `sampleIndex` from 0 through 1,000. The host validates the build-scoped token and returns `notImplemented` for non-debuggable packages. This is not a product API. |
| `requestPhotoAccess` | none | `{state, sdkInt, requiredPermissions}` after the system prompt |
| `ensureLegacyExportPermission` | none | `{state, sdkInt, requiredPermission}`; API <= 28 requests `WRITE_EXTERNAL_STORAGE` at export destination time (never at startup); state is `notRequired`\|`granted`\|`notDetermined`\|`denied` |
| `persistUriPermissions` | `{uris: List<String>}`; content URIs returned by the Android picker | `{requestedCount, persistedCount, rejectedCount, warningCode?}` |
| `getPendingSharedImages` | `{consume?: bool}`; default `false` (peek) | List of normalized asset maps |
| `acknowledgeSharedImages` | `{localPaths: List<String>}` after durable Rust project creation | `{acknowledgedCount, remainingCount}` |
| `queryRecentScreenshots` | `{limit?: int, sinceEpochMillis?: int}`; native limit is 1–100 and the default window is 30 days | `{assets: List<normalized asset maps>, skippedCount, skipped: List<{reference, displayName, code, message}>}`; per-item normalization failures are structured, never a silent drop |
| `extractVideoFrames` | `{operationId, reference, displayName, maximumFrames, byteQuota}`; reference is a picker-granted `content://` URI or local path, maximum is 120, and the quota bounds staged PNG bytes | `{displayName, originalReference, durationMs, frames: List<{timestampMs, asset}>}`; references returned to Dart are managed local paths |
| `cancelVideoFrameExtraction` | `{operationId}` | `{accepted}`; cooperative cancellation for an active extraction |
| `startScreenCapture` | `{maxDurationMs, framesPerSecond, maxWidth, maxHeight, includeAudio}`; foreground-only, max 5 minutes/60 fps/2560 px; Android shows the system MediaProjection consent UI | `{captureId}`; the recording is written to app cache and no frames cross the channel |
| `stopScreenCapture` | `{captureId}` | `{localPath, displayName, mimeType}` after the MP4 trailer is finalized; the returned path is app-managed and temporary |
| `cancelScreenCapture` | `{captureId}` | `null`; the active recorder and partial file are deleted |
| `saveExport` | `{sourcePath, displayName, mimeType?, relativePath?}` | `{uri, displayName, mimeType, relativePath, byteLength}`; supports `image/png`, `image/jpeg`, `image/webp`, and `application/pdf`; API <= 28 fails with `permission_required` until `ensureLegacyExportPermission` reports `granted` |
| `selectSlicedExportTree` | none | `{treeUri}` after writable SAF folder selection, or `null` when cancelled |
| `publishSlicedExport` | `{sourceDirectory, treeUri, collectionName}`; source must be app-managed cache output | `{collectionReference, sliceReferences}` in render order |
| `discardSlicedExport` | `{sourceDirectory}`; app-managed cache output only | `{discarded: true}` |
| `shareFiles` | `{references: List<String>, text?, subject?}`; references are local paths or granted `content://` URIs | `{launched: true, count}` after the chooser launches |
| `requestDeleteOriginals` | `{originalReferences: List<String>, permanent?: bool}`; MediaStore URIs only | `{approved, action: "trash"|"delete", count}` after Android 11+ consent |
| `releaseTemporaryAssets` | `{localPaths: List<String>}` | `{deletedCount, preservedPendingCount}`; accepts app-owned paths under `cache/normalized`, `cache/live-captures`, `cache/stitcher_exports`, and `cache/file_picker`; unacknowledged share files are preserved |

Photo-access `state` is one of `notDetermined`, `denied`, `limited`, or
`full`. `limited` is reported for Android Selected Photos Access.

Each normalized asset contains:

```text
id, contentHash, localPath, originalReference, displayName,
capturedAtEpochMillis, capturedAtUtc, width, height, orientation,
byteLength, mimeType, sourcePlatform, isTemporary, bucketName, relativePath
```

`id` and `contentHash` use `sha256:<hex>`. `sourcePlatform` is `android`.
Nullable provider metadata remains `null`; `localPath` always identifies a
streamed, hash-named cache file.

The shared-image queue is persisted across activity/process recreation. Dart
peeks it on startup and acknowledges individual normalized paths only after
Rust has saved and analyzed durable project copies. Cancelling import leaves
the native queue and its cache files intact for a later launch.

The capability map contains:

```text
contractVersion, sdkInt, foregroundOnly, canDiscoverScreenshots,
canReceiveSharedImages, canSaveToMediaStore, requiresLegacyExportPermission,
legacyExportPermission, canExportSlicedImages, canShareFiles,
canDeleteOriginalAssets, canImportVideo, canLiveCapture,
liveCaptureForegroundOnly, liveCaptureAudio, supportsBatchDeleteConsent,
supportsLimitedPhotoAccess, requiredPhotoPermissions, photoAccess
```

Deletion consent is exposed on Android 11+ only. Discovery handles both full
and selected-photo access. Pre-Android 10 export requires legacy
`WRITE_EXTERNAL_STORAGE`, requested through `ensureLegacyExportPermission`
only when the user first exports; that permission is manifest-capped to
Android 9.

Live capture is foreground-only in contract version 2. Android uses
MediaProjection and writes H.264/AAC-free MP4 output directly to
`cache/live-captures/`. The native implementation rejects `includeAudio` with
`live_capture_audio_unsupported` because enabling microphone/system audio would
require a separate runtime permission and foreground-service type contract.
The five-minute duration, 60-fps, 2,560-pixel, aspect-preserving even-dimension,
and one-active-session limits are enforced natively as well as by Dart options.
`stopScreenCapture` is the only success boundary: it returns after the recorder
has released its display and written a non-empty, finalized MP4 file.
`cancelScreenCapture` is idempotent and completes cleanly without throwing from
Dart's `LiveCaptureHandle.cancel()` while removing partial output; calling
`stop()` after cancellation throws `live_capture_cancelled`.

## Android to Dart

Android invokes `hostEvent` with:

```text
{
  type: "mediaStoreChanged" | "sharedImagesAvailable" | "videoImportProgress",
  payload: Map<String, Object?>,
  contractVersion: 2
}
```

`mediaStoreChanged` is debounced and emitted only while the activity is in the
foreground. `sharedImagesAvailable` reports `acceptedCount`, `rejectedCount`,
and `overflowCount`; at most 128 distinct shared URIs are normalized. When
the limit is exceeded, `errorCode` is `shared_images_limit_exceeded` and the
overflow items are never copied. Replaced pending cache files are deleted only
when they are below the normalized cache root and are not the newly accepted
path. `videoImportProgress` reports `operationId`, `extractedFrames`,
`totalFrames`, and `stagedBytes`.

## Errors

Failures are `PlatformException`s. Dart maps unknown native codes to the typed
`android_media_operation_failed` code. Details always include:

```text
{operation, recoverable, sdkInt, contractVersion, ...operationDetails}
```

All 37 native Kotlin `AndroidMediaErrorCode` wire values (plus 6 Dart adapter
codes, 43 total in `packages/stitcher_android/lib/stitcher_android.dart`) are
contract-tested for Kotlin↔Dart parity:

- **Permissions & host**: `invalid_arguments`, `invalid_media_reference`,
  `permission_required`, `permission_denied`, `permission_request_in_progress`,
  `host_detached`, `unsupported_api`, `deletion_request_in_progress`,
  `persist_uri_permission_failed`, `android_media_operation_failed` (plus Dart
  adapter codes `android_media_plugin_missing`, `android_media_contract_mismatch`,
  `invalid_project_id`, `android_image_picker_failed`,
  `android_video_picker_failed`, `media_permission_denied`).
- **Media, cache & sharing**: `unsupported_media_type`,
  `unsupported_image_data`, `image_decoder_unavailable`, `media_too_large`,
  `media_open_failed`, `empty_media`, `cache_unavailable`,
  `shared_images_limit_exceeded`, `share_cache_unavailable`,
  `share_source_missing`.
- **Exports**: `export_source_missing`, `export_insert_failed`,
  `export_open_failed`, `export_publish_failed`, `export_directory_failed`,
  `export_name_exhausted`, `invalid_relative_path`.
- **Recording import**: `video_decode_failed`, `video_frame_encode_failed`,
  `video_import_cancelled`, `video_staging_quota_exceeded`.
- **Live capture**: `live_capture_in_progress`, `live_capture_not_found`,
  `live_capture_audio_unsupported`, `live_capture_start_failed`,
  `live_capture_failed`, `live_capture_cancelled`.

No native stack trace, provider URI, signing secret, or image buffer is
included in an error payload.

## Lifecycle and storage guarantees

- Share-intent grants are copied immediately on a single I/O executor.
- MediaStore observation is registered in `onStart` and removed in `onStop`.
- No background worker, network permission, or background media scan is used.
- Import copies are streamed with a 512 MiB per-item safety limit and SHA-256
  hashing; PNG/JPEG/WebP use bounds-only decoding in Kotlin, while HEIF/AVIF
  inputs are bounded-transcoded via Android's native decoder to lossless PNG
  under `cache/normalized/` so Rust receives working-space pixels (or return
  `image_decoder_unavailable` when the device lacks a native decoder).
- Recording import uses `MediaMetadataRetriever`, samples strictly increasing
  timestamps at a duration-aware interval with a hard 120-frame ceiling, and
  commits full-resolution PNG frames under `normalized/video-import/` only
  after the complete batch succeeds. Provider URIs never leave the native call.
- Live capture runs a non-exported `mediaProjection` foreground service
  (`MediaProjectionForegroundService`) strictly for the active capture session,
  acquiring `MediaProjection` only after `startForeground()` completes,
  registers a stop callback, releases the display/projection and stops the
  foreground service on every exit, and schedules native maximum-duration
  cleanup. The app does not advertise audio recording permission or run any
  background capture outside an active user-initiated session.
- MediaStore exports use `IS_PENDING` on Android 10+ and are removed if writing
  or publishing fails.
- Sliced exports render under app cache, then SAF creates a child folder and
  streams each PNG directly through `ContentResolver`. Partial provider output
  is deleted on caught failures; folder access and publication are
  foreground-only and are not resumed after process death.
- FileProvider exposes only `cache/shared-outbound/`.

The debug-only `memory` evidence operation returns schema-1 samples containing
Android process PSS (including Dalvik/native/other components), Java/native
heap counters, `/proc/self/status` `VmRSS`/`VmHWM` when available, and
`ActivityManager.MemoryInfo` device totals. Values are measurements in the
device process's units (`KiB` for PSS and `bytes` for heap/RSS/device totals),
not host RAM or a claim about a whole emulator. The operation is synchronous
and read-only so a sample can be taken while the single native I/O executor is
staging a recording. The receipt runner caps sample count and cadence; it does
not stream logs or add a production permission, network path, or telemetry
endpoint. Physical-device classification is made by the host's `adb` property
check and is kept separate from the native heuristic in each sample.
