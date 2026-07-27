package com.stitcher.stitcher

import java.io.File

/** Deletes only regular files contained by an explicitly managed cache root. */
internal object ManagedCacheFiles {
    fun deleteFile(root: File, requestedPath: String?): Boolean {
        if (requestedPath.isNullOrBlank()) return false
        val canonicalRoot = runCatching { root.canonicalFile }.getOrNull() ?: return false
        val candidate = runCatching { File(requestedPath).canonicalFile }.getOrNull() ?: return false
        if (
            !candidate.isFile ||
                !candidate.path.startsWith(canonicalRoot.path + File.separator)
        ) {
            return false
        }
        if (!candidate.delete()) return false

        var parent = runCatching { candidate.parentFile?.canonicalFile }.getOrNull()
        while (
            parent != null &&
                parent != canonicalRoot &&
                parent.path.startsWith(canonicalRoot.path + File.separator) &&
                parent.list().isNullOrEmpty()
        ) {
            if (!parent.delete()) break
            parent = runCatching { parent.parentFile?.canonicalFile }.getOrNull()
        }
        return true
    }
}
