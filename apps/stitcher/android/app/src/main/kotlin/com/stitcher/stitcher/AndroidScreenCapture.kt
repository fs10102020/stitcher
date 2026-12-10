package com.stitcher.stitcher

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.hardware.display.DisplayManager
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Surface
import java.io.File
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.max
import kotlin.math.min

internal data class CaptureDisplayMetrics(
    val widthPixels: Int,
    val heightPixels: Int,
    val densityDpi: Int,
)

internal fun interface CaptureVirtualDisplay {
    fun release()
}

internal fun interface CaptureTimerHandle {
    fun cancel()
}

internal interface CaptureTimer {
    fun schedule(delayMillis: Long, action: () -> Unit): CaptureTimerHandle
}

internal interface CaptureMediaRecorder {
    val surface: Any?

    fun configure(
        width: Int,
        height: Int,
        framesPerSecond: Int,
        bitRate: Int,
        outputPath: String,
    )

    fun prepare()

    fun start()

    fun stop()

    fun reset()

    fun release()
}

internal interface CaptureProjectionSession {
    fun registerStopCallback(onProjectionStopped: () -> Unit)

    fun unregisterStopCallback()

    fun createVirtualDisplay(
        width: Int,
        height: Int,
        densityDpi: Int,
        surface: Any?,
    ): CaptureVirtualDisplay?

    fun stopProjection()
}

internal interface CaptureProjectionLease {
    val projection: CaptureProjectionSession

    fun isActive(): Boolean

    fun stopForegroundService()
}

internal interface CaptureEnvironment {
    fun ensureMediaProjectionSupported()

    fun acquireProjection(
        requestId: String,
        resultCode: Int,
        consentToken: Any,
        cancellation: AtomicBoolean,
        onServiceUnexpectedStop: () -> Unit,
    ): CaptureProjectionLease

    fun cancelPendingAcquisition(requestId: String)

    fun displayMetrics(): CaptureDisplayMetrics

    fun cacheDirectory(): File

    fun createMediaRecorder(): CaptureMediaRecorder

    fun createTimer(): CaptureTimer
}

/**
 * Foreground-only MediaProjection capture backed by [MediaProjectionForegroundService].
 *
 * The session writes directly to app cache. Raw frames and the MediaRecorder
 * surface never cross the Flutter channel. The bridge owns the single active
 * session and applies the maximum duration before creating this object.
 */
internal class AndroidScreenCapture(
    private val environment: CaptureEnvironment,
) {
    constructor(activity: Activity) : this(AndroidCaptureEnvironment(activity))

    data class Options(
        val maxDurationMillis: Long,
        val framesPerSecond: Int,
        val maxWidth: Int,
        val maxHeight: Int,
        val includeAudio: Boolean,
    )

    private val stateLock = Any()
    private var active: Session? = null
    private var pendingStart: PendingStart? = null
    private var disposed = false

    fun canStart(): Boolean =
        synchronized(stateLock) {
            !disposed && pendingStart == null && (active == null || active!!.isFinished())
        }

    fun validateStartOptions(options: Options) {
        validate(options)
        if (options.includeAudio) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.LIVE_CAPTURE_AUDIO_UNSUPPORTED,
                message = "Android live capture audio is not enabled in this build.",
            )
        }
    }

    fun start(
        resultCode: Int,
        resultData: Intent,
        options: Options,
    ): Map<String, Any?> = startWithConsent(resultCode, resultData, options)

    internal fun startWithConsent(
        resultCode: Int,
        consentToken: Any?,
        options: Options,
    ): Map<String, Any?> {
        validateStartOptions(options)
        val pending: PendingStart
        var staleCompletedSession: Session? = null
        synchronized(stateLock) {
            if (disposed) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.HOST_DETACHED,
                    message = "The Android host detached before screen capture could start.",
                )
            }
            val currentActive = active
            if (currentActive != null && currentActive.isFinished()) {
                staleCompletedSession = currentActive
                active = null
            } else if (currentActive != null || pendingStart != null) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.LIVE_CAPTURE_IN_PROGRESS,
                    message = "Another live capture is already active.",
                )
            }
            environment.ensureMediaProjectionSupported()
            if (resultCode != Activity.RESULT_OK || consentToken == null) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.PERMISSION_DENIED,
                    message = "Screen-capture permission was not granted.",
                )
            }
            pending = PendingStart(UUID.randomUUID().toString())
            pendingStart = pending
        }
        staleCompletedSession?.cancel()
        val nonNullConsentToken =
            consentToken
                ?: throw HostBridgeException(
                    code = AndroidMediaErrorCode.PERMISSION_DENIED,
                    message = "Screen-capture permission was not granted.",
                )

        val sessionRef = AtomicReference<Session?>(null)
        var lease: CaptureProjectionLease? = null
        try {
            lease =
                environment.acquireProjection(
                    requestId = pending.requestId,
                    resultCode = resultCode,
                    consentToken = nonNullConsentToken,
                    cancellation = pending.cancellation,
                    onServiceUnexpectedStop = {
                        sessionRef.get()?.onForegroundServiceStopped()
                    },
                )
            val createdSession = Session(environment, lease, options)
            sessionRef.set(createdSession)
            if (!lease.isActive()) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED,
                    message = "The screen-capture foreground service stopped unexpectedly.",
                )
            }
            if (pending.cancellation.get()) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.HOST_DETACHED,
                    message = "The Android host detached before screen capture could start.",
                )
            }
            createdSession.prepareAndStart()
            synchronized(stateLock) {
                if (pendingStart === pending) pendingStart = null
                if (disposed || pending.cancellation.get()) {
                    throw HostBridgeException(
                        code = AndroidMediaErrorCode.HOST_DETACHED,
                        message = "The Android host detached before screen capture could start.",
                    )
                }
                active = createdSession
            }
            return mapOf("captureId" to createdSession.id)
        } catch (error: Throwable) {
            synchronized(stateLock) {
                if (pendingStart === pending) pendingStart = null
            }
            val createdSession = sessionRef.get()
            if (createdSession != null) {
                createdSession.cancel()
            } else if (lease != null) {
                runCatching { lease.projection.stopProjection() }
                runCatching { lease.stopForegroundService() }
            }
            if (error is HostBridgeException) throw error
            throw HostBridgeException(
                code = AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED,
                message = "Android could not start screen capture.",
                cause = error,
            )
        }
    }

    fun stop(captureId: String): Map<String, Any?> {
        val session = consumeSession(captureId)
        return session.stop()
    }

    fun cancel(captureId: String) {
        val session = consumeSession(captureId)
        session.cancel()
    }

    fun dispose() {
        val pendingToCancel: PendingStart?
        val activeToCancel: Session?
        synchronized(stateLock) {
            disposed = true
            pendingToCancel = pendingStart
            pendingToCancel?.cancellation?.set(true)
            activeToCancel = active
            active = null
        }
        pendingToCancel?.let { environment.cancelPendingAcquisition(it.requestId) }
        activeToCancel?.cancel()
    }

    private fun consumeSession(captureId: String): Session {
        if (captureId.isBlank()) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.INVALID_ARGUMENTS,
                message = "A captureId is required.",
            )
        }
        return synchronized(stateLock) {
            val session = active
            if (session == null || session.id != captureId) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.LIVE_CAPTURE_NOT_FOUND,
                    message = "The requested live capture is no longer active.",
                )
            }
            active = null
            session
        }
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

    private class PendingStart(
        val requestId: String,
        val cancellation: AtomicBoolean = AtomicBoolean(false),
    )

    private class Session(
        private val environment: CaptureEnvironment,
        private val lease: CaptureProjectionLease,
        private val options: Options,
    ) {
        val id: String = UUID.randomUUID().toString()
        private val sessionLock = Any()
        private val timer = environment.createTimer()
        private var timerHandle: CaptureTimerHandle? = null
        private var recorder: CaptureMediaRecorder? = null
        private var display: CaptureVirtualDisplay? = null
        private var output: File? = null
        private var started = false
        private var finished = false
        private var recorderStopFailed = false

        fun isFinished(): Boolean = synchronized(sessionLock) { finished }

        fun prepareAndStart() {
            synchronized(sessionLock) {
                if (finished) {
                    throw HostBridgeException(
                        code = AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED,
                        message = "The screen-capture foreground service stopped unexpectedly.",
                    )
                }
                val metrics = environment.displayMetrics()
                val (width, height) =
                    computeCaptureDimensions(
                        sourceWidth = metrics.widthPixels,
                        sourceHeight = metrics.heightPixels,
                        maxWidth = options.maxWidth,
                        maxHeight = options.maxHeight,
                    )
                val directory = environment.cacheDirectory()
                if (!directory.mkdirs() && !directory.isDirectory) {
                    throw HostBridgeException(
                        code = AndroidMediaErrorCode.CACHE_UNAVAILABLE,
                        message = "The Android live-capture cache could not be created.",
                    )
                }
                val target = File(directory, "$id.mp4")
                output = target
                val mediaRecorder = environment.createMediaRecorder()
                recorder = mediaRecorder
                mediaRecorder.configure(
                    width = width,
                    height = height,
                    framesPerSecond = options.framesPerSecond,
                    bitRate =
                        min(
                            8_000_000,
                            max(1_000_000, width * height * options.framesPerSecond / 2),
                        ),
                    outputPath = target.path,
                )
                mediaRecorder.prepare()
                lease.projection.registerStopCallback {
                    synchronized(sessionLock) {
                        if (!finished) finishLocked(deleteOutput = false)
                    }
                }
                val virtualDisplay =
                    lease.projection.createVirtualDisplay(
                        width = width,
                        height = height,
                        densityDpi = metrics.densityDpi,
                        surface = mediaRecorder.surface,
                    ) ?: throw IllegalStateException("MediaProjection returned no display")
                display = virtualDisplay
                if (!lease.isActive()) {
                    throw HostBridgeException(
                        code = AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED,
                        message = "The screen-capture foreground service stopped unexpectedly.",
                    )
                }
                mediaRecorder.start()
                started = true
                timerHandle =
                    timer.schedule(options.maxDurationMillis) {
                        synchronized(sessionLock) {
                            if (!finished) finishLocked(deleteOutput = false)
                        }
                    }
            }
        }

        fun onForegroundServiceStopped() {
            synchronized(sessionLock) {
                if (!finished) finishLocked(deleteOutput = false)
            }
        }

        fun stop(): Map<String, Any?> {
            synchronized(sessionLock) {
                if (!finished) finishLocked(deleteOutput = false)
                val file = output
                if (recorderStopFailed || file == null || !file.isFile || file.length() <= 0L) {
                    runCatching { file?.delete() }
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
            synchronized(sessionLock) {
                if (!finished) {
                    finishLocked(deleteOutput = true)
                } else {
                    runCatching { output?.delete() }
                }
            }
        }

        private fun finishLocked(deleteOutput: Boolean) {
            if (finished) return
            finished = true
            runCatching { timerHandle?.cancel() }
            timerHandle = null
            if (started) {
                val stopResult = runCatching { recorder?.stop() }
                if (stopResult.isFailure) {
                    recorderStopFailed = true
                }
            }
            runCatching { recorder?.reset() }
            runCatching { recorder?.release() }
            recorder = null
            runCatching { display?.release() }
            display = null
            runCatching { lease.projection.unregisterStopCallback() }
            runCatching { lease.projection.stopProjection() }
            runCatching { lease.stopForegroundService() }
            if (deleteOutput || recorderStopFailed) runCatching { output?.delete() }
        }
    }

    companion object {
        internal const val MIN_DURATION_MILLIS = 1_000L
        internal const val MAX_DURATION_MILLIS = 5L * 60L * 1_000L
        internal const val MAX_DIMENSION = 2_560

        internal fun computeCaptureDimensions(
            sourceWidth: Int,
            sourceHeight: Int,
            maxWidth: Int,
            maxHeight: Int,
        ): Pair<Int, Int> {
            val srcW = max(160, sourceWidth)
            val srcH = max(160, sourceHeight)
            val boundW = max(160, (maxWidth / 2) * 2)
            val boundH = max(160, (maxHeight / 2) * 2)
            val scale = min(1.0, min(boundW.toDouble() / srcW, boundH.toDouble() / srcH))
            val scaledW = ((srcW * scale).toInt() / 2) * 2
            val scaledH = ((srcH * scale).toInt() / 2) * 2
            return scaledW.coerceIn(160, boundW) to scaledH.coerceIn(160, boundH)
        }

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

private class AndroidCaptureEnvironment(
    private val activity: Activity,
) : CaptureEnvironment {
    private val appContext: Context = activity.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun ensureMediaProjectionSupported() {
        if (appContext.getSystemService(Context.MEDIA_PROJECTION_SERVICE) !is MediaProjectionManager) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.UNSUPPORTED_API,
                message = "Android MediaProjection is not available on this device.",
            )
        }
    }

    override fun acquireProjection(
        requestId: String,
        resultCode: Int,
        consentToken: Any,
        cancellation: AtomicBoolean,
        onServiceUnexpectedStop: () -> Unit,
    ): CaptureProjectionLease {
        val resultData =
            consentToken as? Intent
                ?: throw HostBridgeException(
                    code = AndroidMediaErrorCode.PERMISSION_DENIED,
                    message = "Screen-capture permission was not granted.",
                )
        val lease =
            MediaProjectionForegroundService.acquireProjection(
                context = appContext,
                requestId = requestId,
                resultCode = resultCode,
                resultData = resultData,
                cancellation = cancellation,
                onServiceUnexpectedStop = onServiceUnexpectedStop,
            )
        return AndroidCaptureProjectionLease(lease, mainHandler)
    }

    override fun cancelPendingAcquisition(requestId: String) {
        MediaProjectionForegroundService.cancelPending(requestId)
    }

    override fun displayMetrics(): CaptureDisplayMetrics {
        val densityDpi = activity.resources.displayMetrics.densityDpi
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = activity.windowManager.maximumWindowMetrics.bounds
            CaptureDisplayMetrics(
                widthPixels = bounds.width(),
                heightPixels = bounds.height(),
                densityDpi = densityDpi,
            )
        } else {
            val metrics = activity.resources.displayMetrics
            CaptureDisplayMetrics(
                widthPixels = metrics.widthPixels,
                heightPixels = metrics.heightPixels,
                densityDpi = densityDpi,
            )
        }
    }

    override fun cacheDirectory(): File = File(appContext.cacheDir, "live-captures")

    override fun createMediaRecorder(): CaptureMediaRecorder {
        val recorder =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                MediaRecorder(appContext)
            } else {
                @Suppress("DEPRECATION")
                MediaRecorder()
            }
        return AndroidCaptureMediaRecorder(recorder)
    }

    override fun createTimer(): CaptureTimer =
        object : CaptureTimer {
            override fun schedule(delayMillis: Long, action: () -> Unit): CaptureTimerHandle {
                val runnable = Runnable { action() }
                mainHandler.postDelayed(runnable, delayMillis)
                return CaptureTimerHandle { mainHandler.removeCallbacks(runnable) }
            }
        }
}

private class AndroidCaptureProjectionLease(
    private val lease: ForegroundProjectionLease<MediaProjection>,
    private val mainHandler: Handler,
) : CaptureProjectionLease {
    override val projection: CaptureProjectionSession =
        AndroidCaptureProjectionSession(lease.projection, mainHandler)

    override fun isActive(): Boolean = lease.isActive()

    override fun stopForegroundService() {
        lease.stopService()
    }
}

private class AndroidCaptureProjectionSession(
    private val projection: MediaProjection,
    private val mainHandler: Handler,
) : CaptureProjectionSession {
    private var registeredCallback: MediaProjection.Callback? = null

    override fun registerStopCallback(onProjectionStopped: () -> Unit) {
        val callback =
            object : MediaProjection.Callback() {
                override fun onStop() {
                    onProjectionStopped()
                }
            }
        registeredCallback = callback
        projection.registerCallback(callback, mainHandler)
    }

    override fun unregisterStopCallback() {
        val callback = registeredCallback ?: return
        registeredCallback = null
        projection.unregisterCallback(callback)
    }

    override fun createVirtualDisplay(
        width: Int,
        height: Int,
        densityDpi: Int,
        surface: Any?,
    ): CaptureVirtualDisplay? {
        val androidSurface = surface as? Surface ?: return null
        val virtualDisplay =
            projection.createVirtualDisplay(
                "Stitcher live capture",
                width,
                height,
                densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                androidSurface,
                null,
                mainHandler,
            ) ?: return null
        return CaptureVirtualDisplay { virtualDisplay.release() }
    }

    override fun stopProjection() {
        projection.stop()
    }
}

private class AndroidCaptureMediaRecorder(
    private val recorder: MediaRecorder,
) : CaptureMediaRecorder {
    override val surface: Any?
        get() = recorder.surface

    override fun configure(
        width: Int,
        height: Int,
        framesPerSecond: Int,
        bitRate: Int,
        outputPath: String,
    ) {
        recorder.setVideoSource(MediaRecorder.VideoSource.SURFACE)
        recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
        recorder.setVideoEncoder(MediaRecorder.VideoEncoder.H264)
        recorder.setVideoEncodingBitRate(bitRate)
        recorder.setVideoFrameRate(framesPerSecond)
        recorder.setVideoSize(width, height)
        recorder.setOutputFile(outputPath)
    }

    override fun prepare() {
        recorder.prepare()
    }

    override fun start() {
        recorder.start()
    }

    override fun stop() {
        recorder.stop()
    }

    override fun reset() {
        recorder.reset()
    }

    override fun release() {
        recorder.release()
    }
}
