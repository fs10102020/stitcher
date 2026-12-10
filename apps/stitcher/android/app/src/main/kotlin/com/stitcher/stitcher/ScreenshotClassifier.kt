package com.stitcher.stitcher

import java.util.Locale

internal enum class SupportedInputImageFormat(
    val fileExtension: String,
    val mimeType: String,
) {
    PNG("png", "image/png"),
    JPEG("jpg", "image/jpeg"),
    WEBP("webp", "image/webp"),
    AVIF("avif", "image/avif"),
    HEIF("heic", "image/heic"),
}

/** Pure helpers kept independent from Android so the host heuristics are JVM-testable. */
internal object ScreenshotClassifier {
    private val screenshotMarkers =
        listOf(
            "screenshot",
            "screen shot",
            "screen_capture",
            "screen capture",
            "screencapture",
            "screenshots",
            "captura de pantalla",
            "capture d'ecran",
            "capture d’écran",
            "bildschirmfoto",
            "schermata",
            "スクリーンショット",
            "스크린샷",
            "截屏",
            "屏幕截图",
        )

    fun isScreenshot(
        displayName: String?,
        bucketName: String?,
        relativePath: String?,
    ): Boolean {
        val searchable =
            sequenceOf(displayName, bucketName, relativePath)
                .filterNotNull()
                .joinToString("/")
                .lowercase(Locale.ROOT)
                .replace('\\', '/')
        return screenshotMarkers.any(searchable::contains)
    }

    fun safeFileName(raw: String?, fallback: String): String {
        val cleaned =
            raw
                ?.substringAfterLast('/')
                ?.substringAfterLast('\\')
                ?.replace(Regex("[^A-Za-z0-9._() -]"), "_")
                ?.trim(' ', '.')
                ?.take(120)
                .orEmpty()
        return cleaned.ifBlank { fallback }
    }

    fun extensionFor(displayName: String?, mimeType: String?): String {
        val fromMime =
            when (normalizedMimeType(mimeType)) {
                "image/png" -> "png"
                "image/jpeg", "image/jpg" -> "jpg"
                "image/webp" -> "webp"
                "image/avif" -> "avif"
                "image/heic", "image/heif" -> "heic"
                "application/pdf" -> "pdf"
                else -> null
            }
        if (fromMime != null) return fromMime

        return when (fileExtension(displayName)) {
            "png" -> "png"
            "jpg", "jpeg" -> "jpg"
            "webp" -> "webp"
            "avif" -> "avif"
            "heic", "heif" -> "heic"
            "pdf" -> "pdf"
            else -> "img"
        }
    }

    /**
     * Returns true when provider metadata is compatible with a supported image import.
     * Unknown metadata is allowed here because the stream signature remains the
     * source of truth. Known unsupported image types are rejected before copying.
     */
    fun mayContainSupportedInputImage(displayName: String?, mimeType: String?): Boolean {
        val normalizedMimeType = normalizedMimeType(mimeType)
        val formatFromMime = inputFormatForMimeType(normalizedMimeType)
        if (formatFromMime != null) {
            val formatFromExtension = inputFormatForExtension(fileExtension(displayName))
            return formatFromExtension == null || formatFromExtension == formatFromMime
        }
        if (
            normalizedMimeType != null &&
                normalizedMimeType !in setOf("application/octet-stream", "binary/octet-stream", "image/*")
        ) {
            return false
        }

        val extension = fileExtension(displayName) ?: return true
        return inputFormatForExtension(extension) != null
    }

    /** MediaStore discovery needs positive metadata so unsupported rows do not consume the limit. */
    fun isSupportedInputImageReference(displayName: String?, mimeType: String?): Boolean {
        val normalizedMimeType = normalizedMimeType(mimeType)
        val formatFromMime = inputFormatForMimeType(normalizedMimeType)
        if (formatFromMime != null) {
            val formatFromExtension = inputFormatForExtension(fileExtension(displayName))
            return formatFromExtension == null || formatFromExtension == formatFromMime
        }
        if (
            normalizedMimeType != null &&
                normalizedMimeType !in setOf("application/octet-stream", "binary/octet-stream", "image/*")
        ) {
            return false
        }
        return inputFormatForExtension(fileExtension(displayName)) != null
    }

    fun detectInputImageFormat(header: ByteArray): SupportedInputImageFormat? {
        val isPng =
            header.size >= PNG_SIGNATURE.size &&
                PNG_SIGNATURE.indices.all { index ->
                    (header[index].toInt() and 0xff) == PNG_SIGNATURE[index]
                }
        if (isPng) return SupportedInputImageFormat.PNG

        val isJpeg =
            header.size >= 3 &&
                (header[0].toInt() and 0xff) == 0xff &&
                (header[1].toInt() and 0xff) == 0xd8 &&
                (header[2].toInt() and 0xff) == 0xff
        if (isJpeg) return SupportedInputImageFormat.JPEG

        val isWebp =
            header.size >= 12 &&
                header.copyOfRange(0, 4).contentEquals("RIFF".encodeToByteArray()) &&
                header.copyOfRange(8, 12).contentEquals("WEBP".encodeToByteArray())
        if (isWebp) return SupportedInputImageFormat.WEBP

        if (header.size >= 12 &&
            header.copyOfRange(4, 8).contentEquals("ftyp".encodeToByteArray())
        ) {
            val majorBrand = header.copyOfRange(8, 12).decodeToString()
            if (majorBrand == "avif" || majorBrand == "avis") {
                return SupportedInputImageFormat.AVIF
            }
            val boxSize =
                ((header[0].toInt() and 0xff) shl 24) or
                    ((header[1].toInt() and 0xff) shl 16) or
                    ((header[2].toInt() and 0xff) shl 8) or
                    (header[3].toInt() and 0xff)
            val scanLimit =
                if (boxSize >= 16) minOf(boxSize, header.size) else header.size
            var hasHeifCompatibleBrand = false
            var offset = 16
            while (offset + 4 <= scanLimit) {
                val brand = header.copyOfRange(offset, offset + 4).decodeToString()
                if (brand == "avif" || brand == "avis") {
                    return SupportedInputImageFormat.AVIF
                }
                if (brand in setOf("heic", "heix", "hevc", "hevx")) {
                    hasHeifCompatibleBrand = true
                }
                offset += 4
            }
            return when {
                majorBrand in setOf("heic", "heix", "hevc", "hevx", "mif1", "msf1") ||
                    hasHeifCompatibleBrand -> SupportedInputImageFormat.HEIF
                else -> null
            }
        }
        return null
    }

    fun requiresOptionalNativeDecoder(format: SupportedInputImageFormat): Boolean =
        format == SupportedInputImageFormat.AVIF || format == SupportedInputImageFormat.HEIF

    fun canonicalExportMimeType(mimeType: String?): String? =
        when (normalizedMimeType(mimeType)) {
            "image/png" -> "image/png"
            "image/jpeg", "image/jpg" -> "image/jpeg"
            "image/webp" -> "image/webp"
            "application/pdf" -> "application/pdf"
            else -> null
        }

    fun canonicalExportFileName(displayName: String, mimeType: String): String {
        val expectedExtension =
            when (canonicalExportMimeType(mimeType)) {
                "image/png" -> "png"
                "image/jpeg" -> "jpg"
                "image/webp" -> "webp"
                "application/pdf" -> "pdf"
                else -> return displayName
            }
        val currentExtension = fileExtension(displayName)
        val alreadyMatches =
            currentExtension == expectedExtension ||
                (expectedExtension == "jpg" && currentExtension == "jpeg")
        if (alreadyMatches) return displayName

        val baseName =
            if (currentExtension == null) {
                displayName
            } else {
                displayName.substringBeforeLast('.')
            }.ifBlank { "stitched-export" }
        return "$baseName.$expectedExtension"
    }

    private fun inputFormatForMimeType(mimeType: String?): SupportedInputImageFormat? =
        when (mimeType) {
            "image/png" -> SupportedInputImageFormat.PNG
            "image/jpeg", "image/jpg" -> SupportedInputImageFormat.JPEG
            "image/webp" -> SupportedInputImageFormat.WEBP
            "image/avif" -> SupportedInputImageFormat.AVIF
            "image/heic", "image/heif" -> SupportedInputImageFormat.HEIF
            else -> null
        }

    private fun inputFormatForExtension(extension: String?): SupportedInputImageFormat? =
        when (extension) {
            "png" -> SupportedInputImageFormat.PNG
            "jpg", "jpeg" -> SupportedInputImageFormat.JPEG
            "webp" -> SupportedInputImageFormat.WEBP
            "avif" -> SupportedInputImageFormat.AVIF
            "heic", "heif" -> SupportedInputImageFormat.HEIF
            else -> null
        }

    private fun normalizedMimeType(mimeType: String?): String? =
        mimeType
            ?.substringBefore(';')
            ?.trim()
            ?.lowercase(Locale.ROOT)
            ?.takeIf(String::isNotEmpty)

    private fun fileExtension(displayName: String?): String? =
        displayName
            ?.substringAfterLast('.', "")
            ?.lowercase(Locale.ROOT)
            ?.takeIf { it.length in 2..5 && it.all(Char::isLetterOrDigit) }

    private val PNG_SIGNATURE = intArrayOf(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a)
}
