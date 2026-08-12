package com.stitcher.stitcher

import android.content.ContentResolver
import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

/** Cancellation state is keyed by the caller's unique extraction operation. */
internal class VideoFrameCancellationRegistry {
    private val operations = ConcurrentHashMap<String, AtomicBoolean>()

    fun begin(operationId: String): Boolean =
        operations.putIfAbsent(operationId, AtomicBoolean(false)) == null

    fun isActive(operationId: String): Boolean = operations.containsKey(operationId)

    fun isCancelled(operationId: String): Boolean = operations[operationId]?.get() == true

    fun cancel(operationId: String): Boolean {
        val cancellation = operations[operationId] ?: return false
        cancellation.set(true)
        return true
    }

    fun end(operationId: String) {
        operations.remove(operationId)
    }
}

/**
 * Uses Android's platform media decoder to normalize a bounded recording sample
 * into full-resolution PNG files. No decoded bitmap crosses the method channel.
 * Extraction polls its operation-scoped cancellation state between frames and
 * enforces a cumulative byte quota on the staged frames.
 */
internal class VideoFrameExtractor(private val context: Context) {
    private val cancellationRegistry = VideoFrameCancellationRegistry()

    fun begin(operationId: String) {
        if (
            operationId.isBlank() ||
                !cancellationRegistry.begin(operationId)
        ) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.INVALID_ARGUMENTS,
                message = "A unique video extraction operation ID is required.",
                details = mapOf("field" to "operationId"),
            )
        }
    }

    fun requestCancellation(operationId: String): Boolean =
        cancellationRegistry.cancel(operationId)

    fun finish(operationId: String) {
        cancellationRegistry.end(operationId)
    }

    fun extract(
        operationId: String,
        reference: String,
        requestedDisplayName: String,
        requestedMaximumFrames: Int,
        byteQuota: Long = DEFAULT_BYTE_QUOTA,
        onProgress: (extractedFrames: Int, totalFrames: Int, stagedBytes: Long) -> Unit =
            { _, _, _ -> },
    ): Map<String, Any?> =
        try {
            extractActive(
                operationId,
                reference,
                requestedDisplayName,
                requestedMaximumFrames,
                byteQuota,
                onProgress,
            )
        } finally {
            cancellationRegistry.end(operationId)
        }

    private fun extractActive(
        operationId: String,
        reference: String,
        requestedDisplayName: String,
        requestedMaximumFrames: Int,
        byteQuota: Long,
        onProgress: (extractedFrames: Int, totalFrames: Int, stagedBytes: Long) -> Unit,
    ): Map<String, Any?> {
        if (requestedMaximumFrames < 2) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.INVALID_ARGUMENTS,
                message = "maximumFrames must be at least two.",
                details = mapOf("field" to "maximumFrames"),
            )
        }
        if (byteQuota <= 0L) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.INVALID_ARGUMENTS,
                message = "byteQuota must be positive.",
                details = mapOf("field" to "byteQuota"),
            )
        }
        if (!cancellationRegistry.isActive(operationId)) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.INVALID_ARGUMENTS,
                message = "The video extraction operation is no longer active.",
                details = mapOf("field" to "operationId"),
            )
        }
        val maximumFrames = requestedMaximumFrames.coerceAtMost(VideoFrameSampling.MAXIMUM_FRAMES)
        val displayName = safeDisplayName(requestedDisplayName)
        val cacheRoot = File(context.cacheDir, "normalized/video-import")
        val importId = UUID.randomUUID().toString()
        val stagingDirectory = File(cacheRoot, ".$importId.tmp")
        val finalDirectory = File(cacheRoot, importId)
        val retriever = MediaMetadataRetriever()
        try {
            if (!cacheRoot.mkdirs() && !cacheRoot.isDirectory) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.CACHE_UNAVAILABLE,
                    message = "The video import cache could not be created.",
                )
            }
            if (!stagingDirectory.mkdir()) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.CACHE_UNAVAILABLE,
                    message = "A temporary video import directory could not be created.",
                )
            }
            setDataSource(retriever, reference)
            throwIfCancelled(operationId)
            val durationMillis =
                retriever
                    .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                    ?.toLongOrNull()
                    ?.takeIf { it > 0L }
                    ?: throw HostBridgeException(
                        code = AndroidMediaErrorCode.EMPTY_MEDIA,
                        message = "The selected recording has no usable duration.",
                    )
            val videoWidth =
                retriever
                    .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                    ?.toIntOrNull()
                    ?: 0
            val videoHeight =
                retriever
                    .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                    ?.toIntOrNull()
                    ?: 0
            if (videoWidth <= 0 || videoHeight <= 0) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.UNSUPPORTED_MEDIA_TYPE,
                    message = "The selected media does not contain a decodable video track.",
                )
            }

            val encodedFrames = mutableListOf<EncodedVideoFrame>()
            var stagedBytes = 0L
            val timestamps = VideoFrameSampling.timestamps(durationMillis, maximumFrames)
            onProgress(0, timestamps.size, 0L)
            for (timestampMillis in timestamps) {
                throwIfCancelled(operationId)
                val bitmap =
                    retriever.getFrameAtTime(
                        timestampMillis * 1_000L,
                        MediaMetadataRetriever.OPTION_CLOSEST,
                    ) ?: continue
                try {
                    val frame =
                        encodeFrame(
                            bitmap,
                            stagingDirectory,
                            encodedFrames.size,
                            timestampMillis,
                        )
                    stagedBytes += frame.stagedBytes
                    if (stagedBytes > byteQuota) {
                        throw HostBridgeException(
                            code = AndroidMediaErrorCode.VIDEO_STAGING_QUOTA_EXCEEDED,
                            message = "Decoded frames exceed the video staging quota; choose a shorter recording.",
                        )
                    }
                    encodedFrames += frame
                    onProgress(encodedFrames.size, timestamps.size, stagedBytes)
                } finally {
                    bitmap.recycle()
                }
            }
            if (encodedFrames.size < 2) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.VIDEO_DECODE_FAILED,
                    message = "Android could not decode enough distinct recording frames.",
                )
            }
            throwIfCancelled(operationId)
            if (!stagingDirectory.renameTo(finalDirectory)) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.CACHE_UNAVAILABLE,
                    message = "The decoded video frames could not be committed to cache.",
                )
            }

            val finalRoot = finalDirectory.canonicalFile
            return mapOf(
                "displayName" to displayName,
                // The provider URI remains native-only. The batch exposes only
                // its managed directory as a stable cleanup/debug reference.
                "originalReference" to finalRoot.path,
                "durationMs" to durationMillis,
                "frames" to
                    encodedFrames.mapIndexed { index, frame ->
                        val frameFile = File(finalRoot, frame.fileName).canonicalFile
                        mapOf(
                            "timestampMs" to frame.timestampMillis,
                            "asset" to
                                mapOf(
                                    "id" to "android-video-$importId-$index",
                                    "displayName" to frame.fileName,
                                    "localPath" to frameFile.path,
                                    "originalReference" to frameFile.path,
                                    "width" to frame.width,
                                    "height" to frame.height,
                                    "byteLength" to frameFile.length(),
                                    "mimeType" to "image/png",
                                    "sourcePlatform" to "android",
                                    "isTemporary" to true,
                                ),
                        )
                    },
            )
        } catch (error: Throwable) {
            stagingDirectory.deleteRecursively()
            finalDirectory.deleteRecursively()
            throw error
        } finally {
            runCatching { retriever.release() }
        }
    }

    private fun throwIfCancelled(operationId: String) {
        if (cancellationRegistry.isCancelled(operationId)) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.VIDEO_IMPORT_CANCELLED,
                message = "Video frame extraction was cancelled.",
            )
        }
    }

    private fun setDataSource(retriever: MediaMetadataRetriever, reference: String) {
        try {
            val uri = Uri.parse(reference)
            when {
                uri.scheme == ContentResolver.SCHEME_CONTENT && !uri.authority.isNullOrBlank() ->
                    retriever.setDataSource(context, uri)
                uri.scheme == ContentResolver.SCHEME_FILE -> {
                    val path = uri.path
                    if (path.isNullOrBlank()) throw IllegalArgumentException("Empty file URI")
                    setLocalDataSource(retriever, path)
                }
                uri.scheme.isNullOrBlank() -> setLocalDataSource(retriever, reference)
                else ->
                    throw HostBridgeException(
                        code = AndroidMediaErrorCode.INVALID_MEDIA_REFERENCE,
                        message = "Only content URIs and local video files are supported.",
                    )
            }
        } catch (error: HostBridgeException) {
            throw error
        } catch (error: Throwable) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.MEDIA_OPEN_FAILED,
                message = "Android could not open the selected recording.",
                cause = error,
            )
        }
    }

    private fun setLocalDataSource(retriever: MediaMetadataRetriever, path: String) {
        val source = File(path)
        if (!source.isFile) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.INVALID_MEDIA_REFERENCE,
                message = "The selected recording is no longer available.",
            )
        }
        retriever.setDataSource(source.absolutePath)
    }

    private fun encodeFrame(
        bitmap: Bitmap,
        directory: File,
        index: Int,
        timestampMillis: Long,
    ): EncodedVideoFrame {
        val fileName = "frame-${index.toString().padStart(3, '0')}-${timestampMillis.toString().padStart(12, '0')}.png"
        val destination = File(directory, fileName)
        val temporary = File(directory, ".$fileName.tmp")
        try {
            FileOutputStream(temporary).use { output ->
                if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)) {
                    throw HostBridgeException(
                        code = AndroidMediaErrorCode.VIDEO_FRAME_ENCODE_FAILED,
                        message = "A decoded video frame could not be normalized to PNG.",
                    )
                }
                output.fd.sync()
            }
            if (!temporary.renameTo(destination)) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.CACHE_UNAVAILABLE,
                    message = "A normalized video frame could not be committed to cache.",
                )
            }
            return EncodedVideoFrame(
                timestampMillis = timestampMillis,
                fileName = fileName,
                width = bitmap.width,
                height = bitmap.height,
                stagedBytes = destination.length(),
            )
        } finally {
            temporary.delete()
        }
    }

    private fun safeDisplayName(value: String): String =
        value
            .substringAfterLast('/')
            .substringAfterLast('\\')
            .trim()
            .take(255)
            .ifBlank { "screen-recording" }

    private data class EncodedVideoFrame(
        val timestampMillis: Long,
        val fileName: String,
        val width: Int,
        val height: Int,
        val stagedBytes: Long,
    )

    companion object {
        /** Default byte cap for staged Android recording frames (512 MiB). */
        const val DEFAULT_BYTE_QUOTA: Long = 512L * 1024 * 1024
    }
}
