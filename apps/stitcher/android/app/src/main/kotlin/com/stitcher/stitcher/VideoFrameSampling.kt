package com.stitcher.stitcher

/** Deterministic, duration-aware timestamps for bounded native video decoding. */
internal object VideoFrameSampling {
    const val MAXIMUM_FRAMES = 120
    private const val TARGET_INTERVAL_MILLIS = 500L

    fun timestamps(
        durationMillis: Long,
        requestedMaximumFrames: Int,
    ): List<Long> {
        require(durationMillis > 0L) { "Video duration must be positive." }
        require(requestedMaximumFrames > 0) { "The requested frame limit must be positive." }

        val maximumFrames = requestedMaximumFrames.coerceAtMost(MAXIMUM_FRAMES)
        val lastTimestamp = durationMillis - 1L
        if (maximumFrames == 1 || lastTimestamp == 0L) return listOf(0L)

        val desiredIntervals =
            (((durationMillis - 1L) / TARGET_INTERVAL_MILLIS) + 1L)
                .coerceAtLeast(1L)
        val count =
            (desiredIntervals + 1L)
                .coerceAtMost(maximumFrames.toLong())
                .coerceAtMost(lastTimestamp + 1L)
                .toInt()
        if (count <= 1) return listOf(0L)

        val divisor = count - 1L
        val quotient = lastTimestamp / divisor
        val remainder = lastTimestamp % divisor
        return List(count) { index ->
            val position = index.toLong()
            (quotient * position) + ((remainder * position) / divisor)
        }
    }
}
