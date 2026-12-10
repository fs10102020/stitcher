package com.stitcher.stitcher

import android.Manifest
import android.content.ContentResolver
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.database.Cursor
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import java.io.File
import java.io.FileInputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.math.max

internal data class MediaStoreRow(
    val uri: Uri,
    val displayName: String?,
    val mimeType: String?,
    val byteLength: Long?,
    val capturedAtEpochMillis: Long?,
    val width: Int?,
    val height: Int?,
    val orientationDegrees: Int? = null,
    val bucketName: String?,
    val relativePath: String?,
)

internal class AndroidMediaStore(private val context: Context) {
    private val resolver = context.contentResolver

    fun queryRecentScreenshots(
        limit: Int,
        sinceEpochMillis: Long,
    ): List<MediaStoreRow> {
        val collection =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
            } else {
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            }
        val projection =
            buildList {
                add(MediaStore.Images.Media._ID)
                add(MediaStore.Images.Media.DISPLAY_NAME)
                add(MediaStore.Images.Media.MIME_TYPE)
                add(MediaStore.Images.Media.SIZE)
                add(MediaStore.Images.Media.DATE_TAKEN)
                add(MediaStore.Images.Media.DATE_ADDED)
                add(MediaStore.Images.Media.WIDTH)
                add(MediaStore.Images.Media.HEIGHT)
                add(MediaStore.Images.Media.ORIENTATION)
                add(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    add(MediaStore.Images.Media.RELATIVE_PATH)
                }
            }.toTypedArray()
        val selection = "${MediaStore.Images.Media.DATE_ADDED} >= ?"
        val selectionArgs = arrayOf((sinceEpochMillis / 1000L).toString())
        // Restrict the provider-side result before applying localized screenshot
        // heuristics. This avoids scanning the user's entire media library.
        val candidateLimit = max(128, limit * 16).coerceAtMost(1_000)

        val cursor =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val queryArgs =
                    Bundle().apply {
                        putString(ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
                        putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, selectionArgs)
                        putStringArray(
                            ContentResolver.QUERY_ARG_SORT_COLUMNS,
                            arrayOf(
                                MediaStore.Images.Media.DATE_TAKEN,
                                MediaStore.Images.Media.DATE_ADDED,
                            ),
                        )
                        putInt(
                            ContentResolver.QUERY_ARG_SORT_DIRECTION,
                            ContentResolver.QUERY_SORT_DIRECTION_DESCENDING,
                        )
                        putInt(ContentResolver.QUERY_ARG_LIMIT, candidateLimit)
                    }
                try {
                    resolver.query(collection, projection, queryArgs, null)
                } catch (_: IllegalArgumentException) {
                    // A few OEM providers reject one of the structured query
                    // arguments. The bounded cursor loop below remains safe.
                    resolver.query(
                        collection,
                        projection,
                        selection,
                        selectionArgs,
                        "${MediaStore.Images.Media.DATE_TAKEN} DESC, " +
                            "${MediaStore.Images.Media.DATE_ADDED} DESC",
                    )
                }
            } else {
                resolver.query(
                    collection,
                    projection,
                    selection,
                    selectionArgs,
                    "${MediaStore.Images.Media.DATE_TAKEN} DESC, " +
                        "${MediaStore.Images.Media.DATE_ADDED} DESC",
                )
            }

        val rows = mutableListOf<MediaStoreRow>()
        cursor?.use {
            var visited = 0
            while (it.moveToNext() && rows.size < limit && visited < candidateLimit) {
                visited += 1
                val displayName = it.string(MediaStore.Images.Media.DISPLAY_NAME)
                val bucketName = it.string(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)
                val relativePath =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        it.string(MediaStore.Images.Media.RELATIVE_PATH)
                    } else {
                        null
                    }
                if (!ScreenshotClassifier.isScreenshot(displayName, bucketName, relativePath)) {
                    continue
                }
                val mimeType = it.string(MediaStore.Images.Media.MIME_TYPE)
                if (!ScreenshotClassifier.isSupportedInputImageReference(displayName, mimeType)) {
                    continue
                }

                val id = it.long(MediaStore.Images.Media._ID) ?: continue
                val dateTaken = it.long(MediaStore.Images.Media.DATE_TAKEN)?.takeIf { value -> value > 0 }
                val dateAdded =
                    it.long(MediaStore.Images.Media.DATE_ADDED)
                        ?.takeIf { value -> value > 0 }
                        ?.times(1000L)
                rows +=
                    MediaStoreRow(
                        uri = ContentUris.withAppendedId(collection, id),
                        displayName = displayName,
                        mimeType = mimeType,
                        byteLength = it.long(MediaStore.Images.Media.SIZE),
                        capturedAtEpochMillis = dateTaken ?: dateAdded,
                        width = it.int(MediaStore.Images.Media.WIDTH),
                        height = it.int(MediaStore.Images.Media.HEIGHT),
                        orientationDegrees = it.int(MediaStore.Images.Media.ORIENTATION),
                        bucketName = bucketName,
                        relativePath = relativePath,
                    )
            }
        }

        return rows
    }

    fun saveExport(
        sourcePath: String,
        requestedDisplayName: String,
        requestedMimeType: String?,
        requestedRelativePath: String?,
    ): Map<String, Any?> {
        val source = File(sourcePath)
        if (!source.isFile) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.EXPORT_SOURCE_MISSING,
                message = "The rendered export file does not exist.",
            )
        }
        val mimeType =
            if (requestedMimeType == null) {
                mimeTypeFor(requestedDisplayName)
            } else {
                ScreenshotClassifier.canonicalExportMimeType(requestedMimeType)
                    ?: throw HostBridgeException(
                        code = AndroidMediaErrorCode.UNSUPPORTED_MEDIA_TYPE,
                        message = "Android exports support PNG, JPEG, WebP, and PDF files.",
                        details = mapOf("mimeType" to requestedMimeType),
                    )
            }
        val displayName =
            ScreenshotClassifier.canonicalExportFileName(
                ScreenshotClassifier.safeFileName(
                    requestedDisplayName,
                    "stitched-export.${ScreenshotClassifier.extensionFor(null, mimeType)}",
                ),
                mimeType,
            )
        val relativePath = validatedRelativePath(requestedRelativePath, mimeType)

        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            saveScoped(source, displayName, mimeType, relativePath)
        } else {
            saveLegacy(source, displayName, mimeType, relativePath)
        }
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun saveScoped(
        source: File,
        displayName: String,
        mimeType: String,
        relativePath: String,
    ): Map<String, Any?> {
        val collection =
            if (mimeType.startsWith("image/")) {
                MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            } else {
                MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            }
        val values =
            ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
        val uri =
            resolver.insert(collection, values)
                ?: throw HostBridgeException(
                    code = AndroidMediaErrorCode.EXPORT_INSERT_FAILED,
                    message = "Android could not create the MediaStore export.",
                )
        try {
            val output =
                resolver.openOutputStream(uri, "w")
                    ?: throw HostBridgeException(
                        code = AndroidMediaErrorCode.EXPORT_OPEN_FAILED,
                        message = "Android could not open the MediaStore export for writing.",
                    )
            output.use { destination -> FileInputStream(source).use { it.copyTo(destination) } }
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            if (resolver.update(uri, values, null, null) != 1) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.EXPORT_PUBLISH_FAILED,
                    message = "Android could not publish the completed MediaStore export.",
                )
            }
            return exportReceipt(uri, displayName, mimeType, relativePath, source.length())
        } catch (error: Throwable) {
            runCatching { resolver.delete(uri, null, null) }
            throw error
        }
    }

    @Suppress("DEPRECATION")
    private fun saveLegacy(
        source: File,
        displayName: String,
        mimeType: String,
        relativePath: String,
    ): Map<String, Any?> {
        if (
            ContextCompat.checkSelfPermission(context, Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
                PackageManager.PERMISSION_GRANTED
        ) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.PERMISSION_REQUIRED,
                message = "Storage permission is required to export on this Android version.",
                details = mapOf("requiredPermissions" to listOf(Manifest.permission.WRITE_EXTERNAL_STORAGE)),
            )
        }
        val publicRoot = Environment.getExternalStorageDirectory()
        val directory = File(publicRoot, relativePath)
        if (!directory.mkdirs() && !directory.isDirectory) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.EXPORT_DIRECTORY_FAILED,
                message = "Android could not create the export directory.",
            )
        }
        val destination = uniqueDestination(directory, displayName)
        source.copyTo(destination, overwrite = false)

        val latch = CountDownLatch(1)
        var mediaUri: Uri? = null
        MediaScannerConnection.scanFile(
            context,
            arrayOf(destination.absolutePath),
            arrayOf(mimeType),
        ) { _, uri ->
            mediaUri = uri
            latch.countDown()
        }
        latch.await(10, TimeUnit.SECONDS)
        return exportReceipt(
            mediaUri ?: Uri.fromFile(destination),
            destination.name,
            mimeType,
            relativePath,
            destination.length(),
        )
    }

    private fun exportReceipt(
        uri: Uri,
        displayName: String,
        mimeType: String,
        relativePath: String,
        byteLength: Long,
    ): Map<String, Any?> =
        linkedMapOf(
            "uri" to uri.toString(),
            "displayName" to displayName,
            "mimeType" to mimeType,
            "relativePath" to relativePath,
            "byteLength" to byteLength,
        )

    private fun validatedRelativePath(requested: String?, mimeType: String): String {
        val default =
            if (mimeType.startsWith("image/")) {
                "${Environment.DIRECTORY_PICTURES}/Stitcher"
            } else {
                "${Environment.DIRECTORY_DOWNLOADS}/Stitcher"
            }
        val normalized = requested?.replace('\\', '/')?.trim('/')?.ifBlank { null } ?: default
        val segments = normalized.split('/')
        val requiredRoot =
            if (mimeType.startsWith("image/")) {
                Environment.DIRECTORY_PICTURES
            } else {
                Environment.DIRECTORY_DOWNLOADS
            }
        if (
            segments.any { it.isBlank() || it == "." || it == ".." } ||
                segments.first() != requiredRoot
        ) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.INVALID_RELATIVE_PATH,
                message = "The export path does not match its MediaStore collection.",
                details = mapOf("requiredRoot" to requiredRoot),
            )
        }
        return normalized
    }

    private fun mimeTypeFor(displayName: String): String =
        when (ScreenshotClassifier.extensionFor(displayName, null)) {
            "jpg", "jpeg" -> "image/jpeg"
            "webp" -> "image/webp"
            "avif" -> "image/avif"
            "heic", "heif" -> "image/heic"
            "pdf" -> "application/pdf"
            else -> "image/png"
        }

    private fun uniqueDestination(directory: File, displayName: String): File {
        val direct = File(directory, displayName)
        if (!direct.exists()) return direct
        val extension = displayName.substringAfterLast('.', "")
        val base = if (extension.isEmpty()) displayName else displayName.dropLast(extension.length + 1)
        for (index in 1..10_000) {
            val candidate =
                File(directory, if (extension.isEmpty()) "$base ($index)" else "$base ($index).$extension")
            if (!candidate.exists()) return candidate
        }
        throw HostBridgeException(
            code = AndroidMediaErrorCode.EXPORT_NAME_EXHAUSTED,
            message = "Android could not allocate a unique export name.",
        )
    }

    private fun Cursor.string(column: String): String? {
        val index = getColumnIndex(column)
        return if (index >= 0 && !isNull(index)) getString(index) else null
    }

    private fun Cursor.long(column: String): Long? {
        val index = getColumnIndex(column)
        return if (index >= 0 && !isNull(index)) getLong(index) else null
    }

    private fun Cursor.int(column: String): Int? {
        val index = getColumnIndex(column)
        return if (index >= 0 && !isNull(index)) getInt(index) else null
    }
}
