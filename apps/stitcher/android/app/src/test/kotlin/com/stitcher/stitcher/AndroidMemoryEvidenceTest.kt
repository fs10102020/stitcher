package com.stitcher.stitcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidMemoryEvidenceTest {
    @Test
    fun parsesProcStatusMemoryValuesAsBytes() {
        val parsed =
            AndroidMemoryEvidence.parseProcStatus(
                "Name:\tstitcher\nVmRSS:\t1234 kB\nVmHWM:\t2048 kB\nThreads:\t4\n",
            )

        assertEquals(1_234L * 1024L, parsed["vmRssBytes"])
        assertEquals(2_048L * 1024L, parsed["vmHwmBytes"])
        assertFalse(parsed.containsKey("threads"))
    }

    @Test
    fun ignoresMalformedOrUnsupportedProcStatusLines() {
        val parsed =
            AndroidMemoryEvidence.parseProcStatus(
                "VmRSS: unavailable\nVmHWM: 4 MB\nVmPeak:\t99 kB\n",
            )

        assertTrue(parsed.isEmpty())
    }

    @Test
    fun emulatorHeuristicRecognizesKnownEmulatorAndPhysicalStrings() {
        assertTrue(
            AndroidMemoryEvidence.isLikelyEmulator(
                rawFingerprint = "generic/sdk/generic:34/ABC:userdebug/test-keys",
                rawModel = "sdk_gphone64_x86_64",
                rawProduct = "sdk_gphone64_x86_64",
            ),
        )
        assertFalse(
            AndroidMemoryEvidence.isLikelyEmulator(
                rawFingerprint = "google/panther/panther:14/UQ1A:user/release-keys",
                rawModel = "Pixel 7",
                rawProduct = "panther",
            ),
        )
    }
}
