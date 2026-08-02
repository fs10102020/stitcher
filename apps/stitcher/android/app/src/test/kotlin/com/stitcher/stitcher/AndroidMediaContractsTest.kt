package com.stitcher.stitcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidMediaContractsTest {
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
