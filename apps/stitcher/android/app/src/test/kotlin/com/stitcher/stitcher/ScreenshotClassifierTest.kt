package com.stitcher.stitcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ScreenshotClassifierTest {
    @Test
    fun recognizesNamesBucketsPathsAndLocalizedMarkers() {
        assertTrue(ScreenshotClassifier.isScreenshot("Screenshot_123.png", null, null))
        assertTrue(ScreenshotClassifier.isScreenshot(null, "Screenshots", null))
        assertTrue(
            ScreenshotClassifier.isScreenshot(
                "image.png",
                null,
                "Pictures/スクリーンショット/",
            ),
        )
        assertTrue(ScreenshotClassifier.isScreenshot("Captura de pantalla 1.png", null, null))
        assertFalse(ScreenshotClassifier.isScreenshot("holiday.png", "Camera", "DCIM/Camera/"))
    }

    @Test
    fun sanitizesProviderNamesAndInfersExtensions() {
        assertEquals("evil_name.png", ScreenshotClassifier.safeFileName("../evil:name.png", "image"))
        assertEquals("jpg", ScreenshotClassifier.extensionFor("anything.bin", "image/jpeg"))
        assertEquals("pdf", ScreenshotClassifier.extensionFor("result.pdf", null))
        assertEquals("webp", ScreenshotClassifier.extensionFor("capture.webp", null))
        assertEquals("img", ScreenshotClassifier.extensionFor("no-extension", null))
    }

    @Test
    fun acceptsSupportedImageImportMetadata() {
        assertTrue(ScreenshotClassifier.mayContainSupportedInputImage("capture.bin", "image/png"))
        assertTrue(ScreenshotClassifier.mayContainSupportedInputImage("capture.jpeg", null))
        assertTrue(ScreenshotClassifier.mayContainSupportedInputImage(null, null))
        assertTrue(ScreenshotClassifier.mayContainSupportedInputImage("capture.webp", null))
        assertTrue(ScreenshotClassifier.mayContainSupportedInputImage("capture.avif", "image/avif"))
        assertFalse(ScreenshotClassifier.mayContainSupportedInputImage("capture.jpg", "image/webp"))
        assertFalse(ScreenshotClassifier.mayContainSupportedInputImage("capture.gif", "image/gif"))
        assertFalse(ScreenshotClassifier.mayContainSupportedInputImage("capture.bmp", "image/bmp"))
        assertTrue(ScreenshotClassifier.mayContainSupportedInputImage("capture.heic", "image/heic"))
        assertFalse(ScreenshotClassifier.mayContainSupportedInputImage("capture.tiff", "image/tiff"))

        assertTrue(ScreenshotClassifier.isSupportedInputImageReference("capture.png", null))
        assertTrue(ScreenshotClassifier.isSupportedInputImageReference(null, "image/jpeg"))
        assertFalse(ScreenshotClassifier.isSupportedInputImageReference(null, null))
        assertTrue(ScreenshotClassifier.isSupportedInputImageReference("capture.webp", "image/*"))
    }

    @Test
    fun detectsSupportedImageStreamSignatures() {
        val png = byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a)
        val jpeg = byteArrayOf(0xff.toByte(), 0xd8.toByte(), 0xff.toByte(), 0xe0.toByte())
        val webp = "RIFF0000WEBP".encodeToByteArray()
        val avif = byteArrayOf(0, 0, 0, 0) + "ftypavif".encodeToByteArray()
        val heic = byteArrayOf(0, 0, 0, 0) + "ftypheic".encodeToByteArray()
        val gif = "GIF89a".encodeToByteArray()

        assertEquals(SupportedInputImageFormat.PNG, ScreenshotClassifier.detectInputImageFormat(png))
        assertEquals(SupportedInputImageFormat.JPEG, ScreenshotClassifier.detectInputImageFormat(jpeg))
        assertEquals(SupportedInputImageFormat.WEBP, ScreenshotClassifier.detectInputImageFormat(webp))
        assertEquals(SupportedInputImageFormat.AVIF, ScreenshotClassifier.detectInputImageFormat(avif))
        assertEquals(SupportedInputImageFormat.HEIF, ScreenshotClassifier.detectInputImageFormat(heic))
        assertEquals(null, ScreenshotClassifier.detectInputImageFormat(gif))
    }

    @Test
    fun marksAvifAndHeifAsOptionalNativeDecoderFormats() {
        assertFalse(
            ScreenshotClassifier.requiresOptionalNativeDecoder(
                SupportedInputImageFormat.PNG,
            ),
        )
        assertTrue(
            ScreenshotClassifier.requiresOptionalNativeDecoder(
                SupportedInputImageFormat.AVIF,
            ),
        )
        assertTrue(
            ScreenshotClassifier.requiresOptionalNativeDecoder(
                SupportedInputImageFormat.HEIF,
            ),
        )
    }

    @Test
    fun canonicalizesSupportedExportMetadataWithoutAdvertisingWebp() {
        assertEquals("image/png", ScreenshotClassifier.canonicalExportMimeType("image/png"))
        assertEquals("image/jpeg", ScreenshotClassifier.canonicalExportMimeType("image/jpg"))
        assertEquals("application/pdf", ScreenshotClassifier.canonicalExportMimeType("application/pdf"))
        assertEquals(null, ScreenshotClassifier.canonicalExportMimeType("image/webp"))
        assertEquals(
            "stitched-result.png",
            ScreenshotClassifier.canonicalExportFileName("stitched-result.webp", "image/png"),
        )
        assertEquals(
            "stitched-result.jpeg",
            ScreenshotClassifier.canonicalExportFileName("stitched-result.jpeg", "image/jpeg"),
        )
    }
}
