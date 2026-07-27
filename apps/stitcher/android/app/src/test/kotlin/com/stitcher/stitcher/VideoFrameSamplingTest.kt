package com.stitcher.stitcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class VideoFrameSamplingTest {
    @Test
    fun adaptivelySamplesShortRecordingsAcrossTheWholeDuration() {
        assertEquals(
            listOf(0L, 499L, 999L),
            VideoFrameSampling.timestamps(
                durationMillis = 1_000L,
                requestedMaximumFrames = 120,
            ),
        )
    }

    @Test
    fun capsLongRecordingsAtTheNativeSafetyLimit() {
        val timestamps =
            VideoFrameSampling.timestamps(
                durationMillis = 600_000L,
                requestedMaximumFrames = 240,
            )

        assertEquals(VideoFrameSampling.MAXIMUM_FRAMES, timestamps.size)
        assertEquals(0L, timestamps.first())
        assertEquals(599_999L, timestamps.last())
        assertTrue(timestamps.zipWithNext().all { (above, below) -> below > above })
    }

    @Test
    fun honorsSmallerRequestedLimitAndOneMillisecondMedia() {
        assertEquals(
            listOf(0L, 9_999L),
            VideoFrameSampling.timestamps(
                durationMillis = 10_000L,
                requestedMaximumFrames = 2,
            ),
        )
        assertEquals(
            listOf(0L),
            VideoFrameSampling.timestamps(
                durationMillis = 1L,
                requestedMaximumFrames = 120,
            ),
        )
    }
}
