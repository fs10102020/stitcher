package com.stitcher.stitcher

import android.net.Uri

/** Wire-stable error identifiers shared by every Android media operation. */
internal object AndroidMediaErrorCode {
    const val INVALID_ARGUMENTS = "invalid_arguments"
    const val INVALID_MEDIA_REFERENCE = "invalid_media_reference"
    const val PERMISSION_REQUIRED = "permission_required"
    const val PERMISSION_DENIED = "permission_denied"
    const val PERMISSION_REQUEST_IN_PROGRESS = "permission_request_in_progress"
    const val HOST_DETACHED = "host_detached"
    const val UNSUPPORTED_API = "unsupported_api"
    const val UNSUPPORTED_MEDIA_TYPE = "unsupported_media_type"
    const val UNSUPPORTED_IMAGE_DATA = "unsupported_image_data"
    const val IMAGE_DECODER_UNAVAILABLE = "image_decoder_unavailable"
    const val MEDIA_TOO_LARGE = "media_too_large"
    const val MEDIA_OPEN_FAILED = "media_open_failed"
    const val EMPTY_MEDIA = "empty_media"
    const val CACHE_UNAVAILABLE = "cache_unavailable"
    const val SHARED_IMAGES_LIMIT_EXCEEDED = "shared_images_limit_exceeded"
    const val PERSIST_URI_PERMISSION_FAILED = "persist_uri_permission_failed"
    const val SHARE_CACHE_UNAVAILABLE = "share_cache_unavailable"
    const val SHARE_SOURCE_MISSING = "share_source_missing"
    const val DELETION_REQUEST_IN_PROGRESS = "deletion_request_in_progress"
    const val EXPORT_SOURCE_MISSING = "export_source_missing"
    const val EXPORT_INSERT_FAILED = "export_insert_failed"
    const val EXPORT_OPEN_FAILED = "export_open_failed"
    const val EXPORT_PUBLISH_FAILED = "export_publish_failed"
    const val EXPORT_DIRECTORY_FAILED = "export_directory_failed"
    const val EXPORT_NAME_EXHAUSTED = "export_name_exhausted"
    const val INVALID_RELATIVE_PATH = "invalid_relative_path"
    const val VIDEO_DECODE_FAILED = "video_decode_failed"
    const val VIDEO_FRAME_ENCODE_FAILED = "video_frame_encode_failed"
    const val VIDEO_IMPORT_CANCELLED = "video_import_cancelled"
    const val VIDEO_STAGING_QUOTA_EXCEEDED = "video_staging_quota_exceeded"
    const val LIVE_CAPTURE_IN_PROGRESS = "live_capture_in_progress"
    const val LIVE_CAPTURE_NOT_FOUND = "live_capture_not_found"
    const val LIVE_CAPTURE_AUDIO_UNSUPPORTED = "live_capture_audio_unsupported"
    const val LIVE_CAPTURE_START_FAILED = "live_capture_start_failed"
    const val LIVE_CAPTURE_FAILED = "live_capture_failed"
    const val LIVE_CAPTURE_CANCELLED = "live_capture_cancelled"
    const val ANDROID_MEDIA_OPERATION_FAILED = "android_media_operation_failed"
}

internal data class BoundedSharedUris(
    val accepted: List<Uri>,
    val overflowCount: Int,
)

internal fun boundSharedUris(uris: List<Uri>, maximum: Int): BoundedSharedUris {
    val distinct = LinkedHashSet<Uri>().apply { addAll(uris) }
    val accepted = distinct.take(maximum.coerceAtLeast(0))
    return BoundedSharedUris(accepted, (distinct.size - accepted.size).coerceAtLeast(0))
}
