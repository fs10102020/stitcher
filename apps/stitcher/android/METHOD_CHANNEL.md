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
| `getIntegrationTestState` | Debuggable builds only: `{token, operation: "contract"|"sharedQueue"|"mediaStore", uri?}` | Read-only API-34 journey metadata. The host validates the build-scoped token and returns `notImplemented` for non-debuggable packages. This is not a product API. |
| `requestPhotoAccess` | none | `{state, sdkInt, requiredPermissions}` after the system prompt |
| `ensureLegacyExportPermission` | none | `{state, sdkInt, requiredPermission}`; API <= 28 requests `WRITE_EXTERNAL_STORAGE` at export destination time (never at startup); state is `notRequired`\|`granted`\|`notDetermined`\|`denied` |
| `persistUriPermissions` | `{uris: List<String>}`; content URIs returned by the Android picker | `{requestedCount, persistedCount, rejectedCount, warningCode?}` |
| `getPendingSharedImages` | `{consume?: bool}`; default `false` (peek) | List of normalized asset maps |
| `acknowledgeSharedImages` | `{localPaths: List<String>}` after durable Rust project creation | `{acknowledgedCount, remainingCount}` |
| `queryRecentScreenshots` | `{limit?: int, sinceEpochMillis?: int}`; native limit is 1–100 and the default window is 30 days | `{assets: List<normalized asset maps>, skippedCount, skipped: List<{reference, displayName, code, message}>}`; per-item normalization failures are structured, never a silent drop |
| `extractVideoFrames` | `{operationId, reference, displayName, maximumFrames, byteQuota}`; reference is a picker-granted `content://` URI or local path, maximum is 120, and the quota bounds staged PNG bytes | `{displayName, originalReference, durationMs, frames: List<{timestampMs, asset}>}`; references returned to Dart are managed local paths |
| `cancelVideoFrameExtraction` | `{operationId}` | `{accepted}`; cooperative cancellation for an active extraction |
| `saveExport` | `{sourcePath, displayName, mimeType?, relativePath?}` | `{uri, displayName, mimeType, relativePath, byteLength}`; API <= 28 fails with `permission_required` until `ensureLegacyExportPermission` reports `granted` |
| `selectSlicedExportTree` | none | `{treeUri}` after writable SAF folder selection, or `null` when cancelled |
| `publishSlicedExport` | `{sourceDirectory, treeUri, collectionName}`; source must be app-managed cache output | `{collectionReference, sliceReferences}` in render order |
| `discardSlicedExport` | `{sourceDirectory}`; app-managed cache output only | `{discarded: true}` |
| `shareFiles` | `{references: List<String>, text?, subject?}`; references are local paths or granted `content://` URIs | `{launched: true, count}` after the chooser launches |
| `requestDeleteOriginals` | `{originalReferences: List<String>, permanent?: bool}`; MediaStore URIs only | `{approved, action: "trash"|"delete", count}` after Android 11+ consent |
| `releaseTemporaryAssets` | `{localPaths: List<String>}` | `{deletedCount, preservedPendingCount}`; unacknowledged share files are preserved |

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
canReceiveSharedImages, canSaveToMediaStore, canExportSlicedImages, canShareFiles,
canDeleteOriginalAssets, canImportVideo, supportsBatchDeleteConsent,
supportsLimitedPhotoAccess, requiredPhotoPermissions, photoAccess
```

Deletion consent is exposed on Android 11+ only. Discovery handles both full
and selected-photo access. Pre-Android 10 export requires legacy
`WRITE_EXTERNAL_STORAGE`, requested through `ensureLegacyExportPermission`
only when the user first exports; that permission is manifest-capped to
Android 9.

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

Stable codes include `invalid_arguments`, `permission_required`,
`permission_denied`, `permission_request_in_progress`,
`unsupported_media_type`, `unsupported_image_data`, `media_too_large`,
`unsupported_api`, `deletion_request_in_progress`,
`shared_images_limit_exceeded`, `persist_uri_permission_failed`, and explicit
export/share/cache codes. Video failures additionally use `video_decode_failed`
and `video_frame_encode_failed`. No native stack trace, provider URI, signing secret,
or image buffer is included in an error payload.

## Lifecycle and storage guarantees

- Share-intent grants are copied immediately on a single I/O executor.
- MediaStore observation is registered in `onStart` and removed in `onStop`.
- No service, worker, network permission, or background scan is used.
- Import copies are streamed with a 512 MiB per-item safety limit and SHA-256
  hashing; bitmap decoding is bounds-only.
- Recording import uses `MediaMetadataRetriever`, samples strictly increasing
  timestamps at a duration-aware interval with a hard 120-frame ceiling, and
  commits full-resolution PNG frames under `normalized/video-import/` only
  after the complete batch succeeds. Provider URIs never leave the native call.
- MediaStore exports use `IS_PENDING` on Android 10+ and are removed if writing
  or publishing fails.
- Sliced exports render under app cache, then SAF creates a child folder and
  streams each PNG directly through `ContentResolver`. Partial provider output
  is deleted on caught failures; folder access and publication are
  foreground-only and are not resumed after process death.
- FileProvider exposes only `cache/shared-outbound/`.
