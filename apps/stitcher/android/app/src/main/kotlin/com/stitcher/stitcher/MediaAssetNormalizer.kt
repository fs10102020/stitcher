package com.stitcher.stitcher

import android.content.ContentResolver
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.DigestOutputStream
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
    val orientationDegrees: Int? = null,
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
            val boundWidth = bounds.first
            val boundHeight = bounds.second
            if (boundWidth == null || boundHeight == null) {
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

            val destination: File
            val hash: String
            val finalMimeType: String
            val finalWidth: Int
            val finalHeight: Int
            val finalOrientation: Int
            val displayName: String
            if (ScreenshotClassifier.requiresOptionalNativeDecoder(imageFormat)) {
                if (boundWidth.toLong() * boundHeight.toLong() > MAX_NATIVE_TRANSCODE_PIXELS) {
                    throw HostBridgeException(
                        code = AndroidMediaErrorCode.MEDIA_TOO_LARGE,
                        message = "The imported HEIF/AVIF image exceeds the bounded native transcode pixel limit.",
                        details =
                            mapOf(
                                "width" to boundWidth,
                                "height" to boundHeight,
                                "maxPixels" to MAX_NATIVE_TRANSCODE_PIXELS,
                            ),
                    )
                }
                val transcoded = transcodeToPng(temporary, destinationDirectory, imageFormat)
                temporary.delete()
                destination = transcoded.file
                hash = transcoded.hash
                finalMimeType = "image/png"
                finalWidth = transcoded.width
                finalHeight = transcoded.height
                finalOrientation = 1
                val rawName =
                    ScreenshotClassifier.safeFileName(
                        announcedDisplayName,
                        "shared-image.png",
                    )
                displayName = ScreenshotClassifier.canonicalExportFileName(rawName, "image/png")
            } else {
                displayName =
                    ScreenshotClassifier.safeFileName(
                        announcedDisplayName,
                        "shared-image.${imageFormat.fileExtension}",
                    )
                hash =
                    digest.digest().joinToString("") { byte ->
                        "%02x".format(byte.toInt() and 0xff)
                    }
                destination = File(destinationDirectory, "$hash.${imageFormat.fileExtension}")
                if (destination.exists()) {
                    temporary.delete()
                } else if (!temporary.renameTo(destination)) {
                    temporary.copyTo(destination, overwrite = false)
                    temporary.delete()
                }
                finalMimeType = imageFormat.mimeType
                finalWidth = hints.width?.takeIf { it > 0 } ?: boundWidth
                finalHeight = hints.height?.takeIf { it > 0 } ?: boundHeight
                finalOrientation = exifOrientationFromDegrees(hints.orientationDegrees)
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
                "width" to finalWidth,
                "height" to finalHeight,
                "orientation" to finalOrientation,
                "byteLength" to destination.length(),
                "mimeType" to finalMimeType,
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
            val header = ByteArray(64)
            val byteCount = input.read(header).coerceAtLeast(0)
            ScreenshotClassifier.detectInputImageFormat(header.copyOf(byteCount))
        }

    private fun transcodeToPng(
        source: File,
        destinationDirectory: File,
        imageFormat: SupportedInputImageFormat,
    ): TranscodedPng {
        val bitmap =
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    val imageSource = ImageDecoder.createSource(source)
                    ImageDecoder.decodeBitmap(imageSource) { decoder, _, _ ->
                        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    }
                } else {
                    BitmapFactory.decodeFile(source.absolutePath)
                }
            } catch (error: Throwable) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.IMAGE_DECODER_UNAVAILABLE,
                    message = "Android could not decode ${imageFormat.mimeType} natively.",
                    details =
                        mapOf(
                            "mimeType" to imageFormat.mimeType,
                            "decoderBackend" to "android-native",
                        ),
                    cause = error,
                )
            } ?: throw HostBridgeException(
                code = AndroidMediaErrorCode.IMAGE_DECODER_UNAVAILABLE,
                message = "Android has no native decoder for ${imageFormat.mimeType}.",
                details =
                    mapOf(
                        "mimeType" to imageFormat.mimeType,
                        "decoderBackend" to "android-native",
                    ),
            )
        val transcodedTemp = File.createTempFile(".transcoded-", ".png.part", destinationDirectory)
        try {
            val width = bitmap.width
            val height = bitmap.height
            val pngDigest = MessageDigest.getInstance("SHA-256")
            FileOutputStream(transcodedTemp).use { fileOut ->
                DigestOutputStream(fileOut, pngDigest).use { digestOut ->
                    if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, digestOut)) {
                        throw HostBridgeException(
                            code = AndroidMediaErrorCode.UNSUPPORTED_IMAGE_DATA,
                            message = "Android could not encode the normalized PNG image.",
                        )
                    }
                    digestOut.flush()
                }
                fileOut.fd.sync()
            }
            val hash =
                pngDigest.digest().joinToString("") { byte ->
                    "%02x".format(byte.toInt() and 0xff)
                }
            val destination = File(destinationDirectory, "$hash.png")
            if (destination.exists()) {
                transcodedTemp.delete()
            } else if (!transcodedTemp.renameTo(destination)) {
                transcodedTemp.copyTo(destination, overwrite = false)
                transcodedTemp.delete()
            }
            return TranscodedPng(
                file = destination,
                hash = hash,
                width = width,
                height = height,
            )
        } finally {
            bitmap.recycle()
            if (transcodedTemp.exists()) transcodedTemp.delete()
        }
    }

    private fun exifOrientationFromDegrees(degrees: Int?): Int =
        when (((degrees ?: 0) % 360 + 360) % 360) {
            90 -> 6
            180 -> 3
            270 -> 8
            else -> 1
        }

    private fun formatUtc(epochMillis: Long): String =
        SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
            .apply { timeZone = TimeZone.getTimeZone("UTC") }
            .format(Date(epochMillis))

    private data class TranscodedPng(
        val file: File,
        val hash: String,
        val width: Int,
        val height: Int,
    )

    private data class ProviderMetadata(
        val displayName: String? = null,
        val byteLength: Long? = null,
        val mimeType: String? = null,
        val capturedAtEpochMillis: Long? = null,
    )

    companion object {
        private const val COPY_BUFFER_BYTES = 128 * 1024
        private const val MAX_IMPORT_BYTES = 512L * 1024L * 1024L
        private const val MAX_NATIVE_TRANSCODE_PIXELS = 100_000_000L
    }
}
