package com.stitcher.stitcher

import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CacheRetentionTest {
    @Test
    fun removesOnlyExpiredFilesUnderTheManagedRoot() {
        val sandbox = Files.createTempDirectory("stitcher-cache-retention").toFile()
        try {
            val managed = sandbox.resolve("normalized").apply { mkdirs() }
            val expired = managed.resolve("shared/expired.png").apply {
                parentFile.mkdirs()
                writeBytes(byteArrayOf(1))
                setLastModified(1_000L)
            }
            val recent = managed.resolve("recent.png").apply {
                writeBytes(byteArrayOf(2))
                setLastModified(9_500L)
            }
            val outside = sandbox.resolve("outside.png").apply {
                writeBytes(byteArrayOf(3))
                setLastModified(1_000L)
            }

            val deleted = CacheRetention.pruneExpiredFiles(
                managed,
                maximumAgeMillis = 2_000L,
                nowMillis = 10_000L,
            )

            assertEquals(1, deleted)
            assertFalse(expired.exists())
            assertTrue(recent.exists())
            assertTrue(outside.exists())
        } finally {
            sandbox.deleteRecursively()
        }
    }

    @Test
    fun preservesExpiredFilesStillOwnedByThePendingShareQueue() {
        val sandbox = Files.createTempDirectory("stitcher-pending-share").toFile()
        try {
            val managed = sandbox.resolve("normalized").apply { mkdirs() }
            val pending = managed.resolve("shared-intake/pending.png").apply {
                parentFile.mkdirs()
                writeBytes(byteArrayOf(1))
                setLastModified(1_000L)
            }

            val deleted = CacheRetention.pruneExpiredFiles(
                managed,
                maximumAgeMillis = 2_000L,
                nowMillis = 10_000L,
                protectedPaths = setOf(pending.canonicalPath),
            )

            assertEquals(0, deleted)
            assertTrue(pending.exists())
        } finally {
            sandbox.deleteRecursively()
        }
    }
}
