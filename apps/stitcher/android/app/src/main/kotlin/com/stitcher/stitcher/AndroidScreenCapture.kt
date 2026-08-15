package com.stitcher.stitcher

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Handler
import android.os.Looper
import java.io.File
import java.util.UUID
import kotlin.math.max
import kotlin.math.min

/**
 * Foreground-only MediaProjection capture.
 *
 * The session writes directly to app cache. Raw frames and the MediaRecorder
 * surface never cross the Flutter channel. The bridge owns the single active
 * session and applies the maximum duration before creating this object.
 */
internal class AndroidScreenCapture(private val activity: Activity) {
    data class Options(
        val maxDurationMillis: Long,
        val framesPerSecond: Int,
        val maxWidth: Int,
        val maxHeight: Int,
        val includeAudio: Boolean,
    )

    private var active: Session? = null

    fun canStart(): Boolean = active == null

    fun start(
        resultCode: Int,
        resultData: Intent,
        options: Options,
    ): Map<String, Any?> {
        validate(options)
        if (active != null) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.LIVE_CAPTURE_IN_PROGRESS,
                message = "Another live capture is already active.",
            )
        }
        if (options.includeAudio) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.LIVE_CAPTURE_AUDIO_UNSUPPORTED,
                message = "Android live capture audio is not enabled in this build.",
            )
        }
        val manager =
            activity.getSystemService(Context.MEDIA_PROJECTION_SERVICE)
                as? MediaProjectionManager
                ?: throw HostBridgeException(
                    code = AndroidMediaErrorCode.UNSUPPORTED_API,
                    message = "Android MediaProjection is not available on this device.",
                )
        if (resultCode != Activity.RESULT_OK) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.PERMISSION_DENIED,
                message = "Screen-capture permission was not granted.",
            )
        }
        val projection = manager.getMediaProjection(resultCode, resultData)
            ?: throw HostBridgeException(
                code = AndroidMediaErrorCode.PERMISSION_DENIED,
                message = "Android did not return a MediaProjection session.",
            )
        val session = Session(activity, projection, options)
        try {
            session.prepareAndStart()
        } catch (error: Throwable) {
            session.cancel()
            throw HostBridgeException(
                code = AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED,
                message = "Android could not start screen capture.",
                cause = error,
            )
        }
        active = session
        return mapOf("captureId" to session.id)
    }

    fun stop(captureId: String): Map<String, Any?> {
        val session = requireSession(captureId)
        val output = session.stop()
        active = null
        return output
    }

    fun cancel(captureId: String) {
        val session = requireSession(captureId)
        session.cancel()
        active = null
    }

    fun dispose() {
        active?.cancel()
        active = null
    }

    private fun requireSession(captureId: String): Session {
        if (captureId.isBlank()) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.INVALID_ARGUMENTS,
                message = "A captureId is required.",
            )
        }
        val session = active
        if (session == null || session.id != captureId) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.LIVE_CAPTURE_NOT_FOUND,
                message = "The requested live capture is no longer active.",
            )
        }
        return session
    }

    private fun validate(options: Options) {
        if (
            options.maxDurationMillis !in MIN_DURATION_MILLIS..MAX_DURATION_MILLIS ||
                options.framesPerSecond !in 1..60 ||
                options.maxWidth !in 160..MAX_DIMENSION ||
                options.maxHeight !in 160..MAX_DIMENSION
        ) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.INVALID_ARGUMENTS,
                message = "Live capture options exceed the bounded Android limits.",
            )
        }
    }

    private class Session(
        private val activity: Activity,
        private val projection: MediaProjection,
        private val options: Options,
    ) {
        val id: String = UUID.randomUUID().toString()
        private val handler = Handler(Looper.getMainLooper())
        private var recorder: MediaRecorder? = null
        private var display: VirtualDisplay? = null
        private var output: File? = null
        private var started = false
        private var finished = false

        private val projectionCallback =
            object : MediaProjection.Callback() {
                override fun onStop() {
                    synchronized(this@Session) {
                        if (!finished) finish(deleteOutput = false)
                    }
                }
            }

        fun prepareAndStart() {
            synchronized(this) {
                val metrics = activity.resources.displayMetrics
                val width = min(options.maxWidth, max(160, metrics.widthPixels))
                val height = min(options.maxHeight, max(160, metrics.heightPixels))
                val directory = File(activity.cacheDir, "live-captures")
                if (!directory.mkdirs() && !directory.isDirectory) {
                    throw HostBridgeException(
                        code = AndroidMediaErrorCode.CACHE_UNAVAILABLE,
                        message = "The Android live-capture cache could not be created.",
                    )
                }
                val target = File(directory, "$id.mp4")
                val mediaRecorder = MediaRecorder()
                mediaRecorder.setVideoSource(MediaRecorder.VideoSource.SURFACE)
                mediaRecorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                mediaRecorder.setVideoEncoder(MediaRecorder.VideoEncoder.H264)
                mediaRecorder.setVideoEncodingBitRate(
                    min(8_000_000, max(1_000_000, width * height * options.framesPerSecond / 2)),
                )
                mediaRecorder.setVideoFrameRate(options.framesPerSecond)
                mediaRecorder.setVideoSize(width, height)
                mediaRecorder.setOutputFile(target.path)
                mediaRecorder.prepare()
                projection.registerCallback(projectionCallback, handler)
                val virtualDisplay = projection.createVirtualDisplay(
                    "Stitcher live capture",
                    width,
                    height,
                    metrics.densityDpi,
                    DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                    mediaRecorder.surface,
                    null,
                    handler,
                ) ?: throw IllegalStateException("MediaProjection returned no display")
                mediaRecorder.start()
                recorder = mediaRecorder
                display = virtualDisplay
                output = target
                started = true
                handler.postDelayed({
                    synchronized(this@Session) {
                        if (!finished) finish(deleteOutput = false)
                    }
                }, options.maxDurationMillis)
            }
        }

        fun stop(): Map<String, Any?> {
            synchronized(this) {
                if (!finished) finish(deleteOutput = false)
                val file = output
                if (file == null || !file.isFile || file.length() <= 0L) {
                    throw HostBridgeException(
                        code = AndroidMediaErrorCode.LIVE_CAPTURE_FAILED,
                        message = "Android did not produce a live-capture recording.",
                    )
                }
                return mapOf(
                    "localPath" to file.canonicalPath,
                    "displayName" to file.name,
                    "mimeType" to "video/mp4",
                )
            }
        }

        fun cancel() {
            synchronized(this) {
                if (!finished) finish(deleteOutput = true)
            }
        }

        private fun finish(deleteOutput: Boolean) {
            if (finished) return
            finished = true
            handler.removeCallbacksAndMessages(null)
            runCatching {
                if (started) recorder?.stop()
            }
            runCatching { recorder?.reset() }
            runCatching { recorder?.release() }
            recorder = null
            runCatching { display?.release() }
            display = null
            runCatching { projection.unregisterCallback(projectionCallback) }
            runCatching { projection.stop() }
            if (deleteOutput) runCatching { output?.delete() }
        }
    }

    companion object {
        private const val MIN_DURATION_MILLIS = 1_000L
        private const val MAX_DURATION_MILLIS = 5L * 60L * 1_000L
        private const val MAX_DIMENSION = 2_560

        fun permissionIntent(context: Context): Intent {
            val manager =
                context.getSystemService(Context.MEDIA_PROJECTION_SERVICE)
                    as? MediaProjectionManager
                    ?: throw HostBridgeException(
                        code = AndroidMediaErrorCode.UNSUPPORTED_API,
                        message = "Android MediaProjection is not available on this device.",
                    )
            return manager.createScreenCaptureIntent()
        }
    }
}
