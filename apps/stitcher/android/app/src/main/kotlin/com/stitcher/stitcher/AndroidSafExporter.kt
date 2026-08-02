package com.stitcher.stitcher

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import java.io.File
import java.io.FileInputStream

internal class AndroidSafExporter(private val context: Context) {
    private val resolver = context.contentResolver
    private val stagingRoot = File(context.cacheDir, STAGING_DIRECTORY)

    fun publish(
        sourceDirectory: String,
        rawTreeUri: String,
        requestedCollectionName: String,
    ): Map<String, Any?> {
        val jobDirectory = ownedJobDirectory(sourceDirectory, requireOutput = true)
        val source = File(sourceDirectory).canonicalFile
        val slices = validatedSlices(source)
        val treeUri = Uri.parse(rawTreeUri)
        if (
            treeUri.scheme != ContentResolver.SCHEME_CONTENT ||
                !DocumentsContract.isTreeUri(treeUri)
        ) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.INVALID_MEDIA_REFERENCE,
                message = "The selected SAF export tree is invalid.",
            )
        }
        val parent =
            DocumentsContract.buildDocumentUriUsingTree(
                treeUri,
                DocumentsContract.getTreeDocumentId(treeUri),
            )
        val collectionName = safeCollectionName(requestedCollectionName)
        val collection =
            DocumentsContract.createDocument(
                resolver,
                parent,
                DocumentsContract.Document.MIME_TYPE_DIR,
                collectionName,
            ) ?: throw HostBridgeException(
                code = AndroidMediaErrorCode.EXPORT_DIRECTORY_FAILED,
                message = "The selected provider could not create the sliced export folder.",
            )

        val created = mutableListOf<Uri>()
        val published = mutableListOf<String>()
        try {
            for (slice in slices) {
                val destination =
                    DocumentsContract.createDocument(
                        resolver,
                        collection,
                        "image/png",
                        slice.name,
                    ) ?: throw HostBridgeException(
                        code = AndroidMediaErrorCode.EXPORT_INSERT_FAILED,
                        message = "The selected provider could not create a PNG slice.",
                    )
                created += destination
                val output =
                    resolver.openOutputStream(destination, "w")
                        ?: throw HostBridgeException(
                            code = AndroidMediaErrorCode.EXPORT_OPEN_FAILED,
                            message = "The selected provider could not open a PNG slice.",
                        )
                output.use { target -> FileInputStream(slice).use { it.copyTo(target) } }
                published += destination.toString()
            }
        } catch (error: Throwable) {
            var childrenRolledBack = true
            for (uri in created.asReversed()) {
                if (
                    !runCatching {
                        DocumentsContract.deleteDocument(resolver, uri)
                    }.getOrDefault(false)
                ) {
                    childrenRolledBack = false
                }
            }
            val collectionRolledBack =
                runCatching {
                    DocumentsContract.deleteDocument(resolver, collection)
                }.getOrDefault(false)
            val bridgeError = error as? HostBridgeException
            throw HostBridgeException(
                code = bridgeError?.code ?: AndroidMediaErrorCode.EXPORT_PUBLISH_FAILED,
                message = bridgeError?.message ?: "The sliced export could not be published.",
                details = bridgeError?.details.orEmpty() +
                    ("rollbackComplete" to (childrenRolledBack && collectionRolledBack)),
                cause = error,
            )
        }

        runCatching { jobDirectory.deleteRecursively() }
        return linkedMapOf(
            "collectionReference" to collection.toString(),
            "sliceReferences" to published,
        )
    }

    fun discard(sourceDirectory: String): Boolean =
        ownedJobDirectory(sourceDirectory, requireOutput = false).deleteRecursively()

    private fun ownedJobDirectory(sourceDirectory: String, requireOutput: Boolean): File {
        val root = stagingRoot.canonicalFile
        val source = File(sourceDirectory).canonicalFile
        val job = source.parentFile?.canonicalFile
            ?: invalidStagingPath()
        if (job.parentFile?.canonicalFile != root || source.parentFile?.canonicalFile != job) {
            invalidStagingPath()
        }
        if (requireOutput && !source.isDirectory) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.EXPORT_SOURCE_MISSING,
                message = "The rendered sliced export directory does not exist.",
            )
        }
        return job
    }

    private fun validatedSlices(source: File): List<File> {
        val entries = source.listFiles()?.toList()
            ?: throw HostBridgeException(
                code = AndroidMediaErrorCode.EXPORT_SOURCE_MISSING,
                message = "The rendered sliced export directory could not be read.",
            )
        val indexed =
            entries.map { file ->
                if (!file.isFile || file.canonicalFile.parentFile != source) invalidSliceSet()
                val match = SLICE_NAME.matchEntire(file.name) ?: invalidSliceSet()
                val index = match.groupValues[1].toIntOrNull() ?: invalidSliceSet()
                if (file.name != "slice_${index.toString().padStart(4, '0')}.png") {
                    invalidSliceSet()
                }
                if (!hasPngSignature(file)) invalidSliceSet()
                index to file
            }.sortedBy { it.first }
        if (indexed.isEmpty() || indexed.withIndex().any { it.index != it.value.first }) {
            invalidSliceSet()
        }
        return indexed.map { it.second }
    }

    private fun hasPngSignature(file: File): Boolean {
        val bytes = ByteArray(PNG_SIGNATURE.size)
        val read = FileInputStream(file).use { it.read(bytes) }
        return read == bytes.size && bytes.contentEquals(PNG_SIGNATURE)
    }

    private fun safeCollectionName(value: String): String {
        val safe = value
            .replace(Regex("[\\u0000-\\u001f/\\\\]+"), "_")
            .trim()
            .trimEnd('.', ' ')
            .take(80)
        return safe.ifBlank { "Stitch slices" }
    }

    private fun invalidStagingPath(): Nothing =
        throw HostBridgeException(
            code = AndroidMediaErrorCode.INVALID_ARGUMENTS,
            message = "The sliced export path is outside app-managed staging.",
        )

    private fun invalidSliceSet(): Nothing =
        throw HostBridgeException(
            code = AndroidMediaErrorCode.EXPORT_SOURCE_MISSING,
            message = "The sliced export is empty, incomplete, or contains an invalid entry.",
        )

    companion object {
        private const val STAGING_DIRECTORY = "stitcher_sliced_exports"
        private val SLICE_NAME = Regex("^slice_(\\d+)\\.png$")
        private val PNG_SIGNATURE =
            byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a)
    }
}
