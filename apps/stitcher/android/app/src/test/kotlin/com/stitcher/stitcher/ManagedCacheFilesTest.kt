package com.stitcher.stitcher

import java.nio.file.Files
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ManagedCacheFilesTest {
    @Test
    fun deletesVideoFrameAndPrunesOnlyEmptyManagedParents() {
        val sandbox = Files.createTempDirectory("stitcher-video-cleanup").toFile()
        try {
            val normalizedRoot = sandbox.resolve("normalized").apply { mkdirs() }
            val batch = normalizedRoot.resolve("video-import/batch").apply { mkdirs() }
            val frame = batch.resolve("frame-000.png").apply { writeBytes(byteArrayOf(1)) }
            val outside = sandbox.resolve("outside.png").apply { writeBytes(byteArrayOf(2)) }

            assertTrue(ManagedCacheFiles.deleteFile(normalizedRoot, frame.path))
            assertFalse(frame.exists())
            assertFalse(batch.exists())
            assertTrue(normalizedRoot.exists())
            assertFalse(ManagedCacheFiles.deleteFile(normalizedRoot, outside.path))
            assertTrue(outside.exists())
        } finally {
            sandbox.deleteRecursively()
        }
    }
}
