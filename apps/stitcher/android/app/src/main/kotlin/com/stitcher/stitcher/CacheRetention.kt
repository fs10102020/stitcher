package com.stitcher.stitcher

import java.io.File

/** Bounded cleanup for files created under an app-owned cache directory. */
internal object CacheRetention {
    fun pruneExpiredFiles(
        root: File,
        maximumAgeMillis: Long,
        nowMillis: Long = System.currentTimeMillis(),
        protectedPaths: Set<String> = emptySet(),
    ): Int {
        if (maximumAgeMillis < 0 || !root.isDirectory) return 0
        val rootPath = runCatching { root.canonicalFile }.getOrNull() ?: return 0
        val expiration = nowMillis - maximumAgeMillis
        var deleted = 0
        rootPath.walkBottomUp().forEach { candidate ->
            if (candidate == rootPath) return@forEach
            val canonical = runCatching { candidate.canonicalFile }.getOrNull()
                ?: return@forEach
            if (!canonical.path.startsWith(rootPath.path + File.separator)) {
                return@forEach
            }
            if (
                canonical.isFile &&
                    canonical.path !in protectedPaths &&
                    canonical.lastModified() < expiration
            ) {
                if (canonical.delete()) deleted += 1
            } else if (canonical.isDirectory && canonical.list().isNullOrEmpty()) {
                canonical.delete()
            }
        }
        return deleted
    }
}
