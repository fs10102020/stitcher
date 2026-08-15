package com.stitcher.stitcher

import android.content.ContentResolver
import android.content.Context
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

internal data class MediaAssetHints(
    val displayName: String? = null,
    val mimeType: String? = null,
    val byteLength: Long? = null,
    val capturedAtEpochMillis: Long? = null,
    val width: Int? = null,
    val height: Int? = null,
    val bucketName: String? = null,
    val relativePath: String? = null,
)

/**
 * Streams provider content into an app-owned cache file while hashing it.
 * No full-resolution buffer is materialized in Kotlin or passed to Flutter.
 */
internal class MediaAssetNormalizer(private val context: Context) {
    private val resolver: ContentResolver = context.contentResolver

    fun normalize(
        uri: Uri,
        cacheBucket: String,
        hints: MediaAssetHints = MediaAssetHints(),
    ): Map<String, Any?> {
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.INVALID_MEDIA_REFERENCE,
                message = "Only granted content URIs can be imported.",
                details = mapOf("scheme" to (uri.scheme ?: "none")),
            )
        }

        val providerMetadata = readProviderMetadata(uri)
        val announcedMimeType = hints.mimeType ?: resolver.getType(uri) ?: providerMetadata.mimeType
        val announcedDisplayName = hints.displayName ?: providerMetadata.displayName
        if (
            !ScreenshotClassifier.mayContainSupportedInputImage(
                announcedDisplayName,
                announcedMimeType,
            )
        ) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.UNSUPPORTED_MEDIA_TYPE,
                message = "The selected file is not a supported image.",
                details =
                    mapOf(
                        "mimeType" to announcedMimeType,
                        "displayName" to announcedDisplayName,
                        "supportedMimeTypes" to listOf("image/png", "image/jpeg", "image/webp", "image/avif", "image/heic", "image/heif"),
                    ),
            )
        }

        val announcedSize = hints.byteLength ?: providerMetadata.byteLength
        if (announcedSize != null && announcedSize > MAX_IMPORT_BYTES) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.MEDIA_TOO_LARGE,
                message = "An imported image exceeds the 512 MiB safety limit.",
                details = mapOf("byteLength" to announcedSize, "maxByteLength" to MAX_IMPORT_BYTES),
            )
        }

        val destinationDirectory = File(context.cacheDir, "normalized/$cacheBucket")
        if (!destinationDirectory.mkdirs() && !destinationDirectory.isDirectory) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.CACHE_UNAVAILABLE,
                message = "The Android import cache could not be created.",
            )
        }

        val temporary = File.createTempFile(".incoming-", ".part", destinationDirectory)
        val digest = MessageDigest.getInstance("SHA-256")
        var copiedBytes = 0L
        try {
            val input =
                resolver.openInputStream(uri)
                    ?: throw HostBridgeException(
                        code = AndroidMediaErrorCode.MEDIA_OPEN_FAILED,
                        message = "Android could not open the selected image.",
                    )
            input.use { source ->
                FileOutputStream(temporary).use { output ->
                    val buffer = ByteArray(COPY_BUFFER_BYTES)
                    while (true) {
                        val read = source.read(buffer)
                        if (read < 0) break
                        copiedBytes += read
                        if (copiedBytes > MAX_IMPORT_BYTES) {
                            throw HostBridgeException(
                                code = AndroidMediaErrorCode.MEDIA_TOO_LARGE,
                                message = "An imported image exceeds the 512 MiB safety limit.",
                                details = mapOf("maxByteLength" to MAX_IMPORT_BYTES),
                            )
                        }
                        digest.update(buffer, 0, read)
                        output.write(buffer, 0, read)
                    }
                    output.fd.sync()
                }
            }

            if (copiedBytes == 0L) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.EMPTY_MEDIA,
                    message = "The selected image contains no data.",
                )
            }

            val imageFormat = detectInputImageFormat(temporary)
            if (imageFormat == null) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.UNSUPPORTED_IMAGE_DATA,
                    message = "The imported stream is not a supported image encoding.",
                    details =
                        mapOf(
                            "mimeType" to announcedMimeType,
                            "displayName" to announcedDisplayName,
                            "supportedMimeTypes" to listOf("image/png", "image/jpeg", "image/webp", "image/avif", "image/heic", "image/heif"),
                        ),
                )
            }
            val bounds = decodeBounds(temporary)
            if (bounds.first == null || bounds.second == null) {
                val decoderUnavailable =
                    ScreenshotClassifier.requiresOptionalNativeDecoder(imageFormat)
                throw HostBridgeException(
                    code =
                        if (decoderUnavailable) {
                            AndroidMediaErrorCode.IMAGE_DECODER_UNAVAILABLE
                        } else {
                            AndroidMediaErrorCode.UNSUPPORTED_IMAGE_DATA
                        },
                    message =
                        if (decoderUnavailable) {
                            "Android has no native decoder for ${imageFormat.mimeType}."
                        } else {
                            "Android could not recognize the shared item as an image."
                        },
                    details =
                        mapOf(
                            "mimeType" to imageFormat.mimeType,
                            "decoderBackend" to if (decoderUnavailable) "android-native" else "unknown",
                        ),
                )
            }
            val displayName =
                ScreenshotClassifier.safeFileName(
                    announcedDisplayName,
                    "shared-image.${imageFormat.fileExtension}",
                )
            val hash =
                digest.digest().joinToString("") { byte ->
                    "%02x".format(byte.toInt() and 0xff)
                }
            val destination = File(destinationDirectory, "$hash.${imageFormat.fileExtension}")
            if (destination.exists()) {
                temporary.delete()
            } else if (!temporary.renameTo(destination)) {
                temporary.copyTo(destination, overwrite = false)
                temporary.delete()
            }
            val capturedAt = hints.capturedAtEpochMillis ?: providerMetadata.capturedAtEpochMillis
            return linkedMapOf(
                "id" to "sha256:$hash",
                "contentHash" to "sha256:$hash",
                "localPath" to destination.absolutePath,
                "originalReference" to uri.toString(),
                "displayName" to displayName,
                "capturedAtEpochMillis" to capturedAt,
                "capturedAtUtc" to capturedAt?.let(::formatUtc),
                "width" to (hints.width?.takeIf { it > 0 } ?: bounds.first),
                "height" to (hints.height?.takeIf { it > 0 } ?: bounds.second),
                "byteLength" to destination.length(),
                "mimeType" to imageFormat.mimeType,
                "sourcePlatform" to "android",
                "isTemporary" to true,
                "bucketName" to hints.bucketName,
                "relativePath" to hints.relativePath,
            )
        } finally {
            if (temporary.exists()) temporary.delete()
        }
    }

    private fun readProviderMetadata(uri: Uri): ProviderMetadata {
        var displayName: String? = null
        var byteLength: Long? = null
        try {
            resolver
                .query(
                    uri,
                    arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                    null,
                    null,
                    null,
                )
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                        if (nameIndex >= 0 && !cursor.isNull(nameIndex)) {
                            displayName = cursor.getString(nameIndex)
                        }
                        if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) {
                            byteLength = cursor.getLong(sizeIndex).takeIf { it >= 0 }
                        }
                    }
                }
        } catch (_: RuntimeException) {
            // Metadata is optional; the granted stream remains the source of truth.
        }
        return ProviderMetadata(
            displayName = displayName,
            byteLength = byteLength,
            mimeType = runCatching { resolver.getType(uri) }.getOrNull(),
        )
    }

    private fun decodeBounds(file: File): Pair<Int?, Int?> {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, options)
        return options.outWidth.takeIf { it > 0 } to options.outHeight.takeIf { it > 0 }
    }

    private fun detectInputImageFormat(file: File): SupportedInputImageFormat? =
        FileInputStream(file).use { input ->
            val header = ByteArray(12)
            val byteCount = input.read(header).coerceAtLeast(0)
            ScreenshotClassifier.detectInputImageFormat(header.copyOf(byteCount))
        }

    private fun formatUtc(epochMillis: Long): String =
        SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
            .apply { timeZone = TimeZone.getTimeZone("UTC") }
            .format(Date(epochMillis))

    private data class ProviderMetadata(
        val displayName: String? = null,
        val byteLength: Long? = null,
        val mimeType: String? = null,
        val capturedAtEpochMillis: Long? = null,
    )

    companion object {
        private const val COPY_BUFFER_BYTES = 128 * 1024
        private const val MAX_IMPORT_BYTES = 512L * 1024L * 1024L
    }
}
