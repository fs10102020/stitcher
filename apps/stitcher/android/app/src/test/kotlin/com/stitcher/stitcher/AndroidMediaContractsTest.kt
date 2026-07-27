package com.stitcher.stitcher

import android.net.Uri
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidMediaContractsTest {
    @Test
    fun sharedUrisAreDeduplicatedAndOverflowIsReported() {
        val uris = (0 until 4).map { Uri.parse("content://media/$it") } +
            Uri.parse("content://media/1")

        val bounded = boundSharedUris(uris, 3)

        assertEquals(3, bounded.accepted.size)
        assertEquals(1, bounded.overflowCount)
        assertEquals("content://media/0", bounded.accepted.first().toString())
    }

    @Test
    fun stableErrorCodesHaveNoWhitespaceOrDynamicOperationSuffix() {
        val codes = listOf(
            AndroidMediaErrorCode.INVALID_ARGUMENTS,
            AndroidMediaErrorCode.PERMISSION_DENIED,
            AndroidMediaErrorCode.SHARED_IMAGES_LIMIT_EXCEEDED,
            AndroidMediaErrorCode.VIDEO_DECODE_FAILED,
            AndroidMediaErrorCode.VIDEO_FRAME_ENCODE_FAILED,
            AndroidMediaErrorCode.ANDROID_MEDIA_OPERATION_FAILED,
        )

        assertTrue(codes.all { it.matches(Regex("[a-z0-9_]+")) })
        assertEquals("shared_images_limit_exceeded", AndroidMediaErrorCode.SHARED_IMAGES_LIMIT_EXCEEDED)
    }
}
