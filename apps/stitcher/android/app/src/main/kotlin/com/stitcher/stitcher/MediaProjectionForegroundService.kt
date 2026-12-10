package com.stitcher.stitcher

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

internal interface ForegroundProjectionLease<TProjection : Any> {
    val projection: TProjection

    fun isActive(): Boolean

    fun stopService()
}

/**
 * Coordinates foreground-service readiness with MediaProjection acquisition so
 * `getMediaProjection()` is never called before `startForeground()` completes.
 */
internal class MediaProjectionForegroundCoordinator<TProjection : Any>(
    private val timeoutMillis: Long = DEFAULT_FOREGROUND_TIMEOUT_MILLIS,
    private val isMainThread: () -> Boolean = { Looper.myLooper() == Looper.getMainLooper() },
) {
    private val lock = Any()
    private var pending: PendingRequest<TProjection>? = null
    private var activeRequestId: String? = null
    private var activeUnexpectedStop: (() -> Unit)? = null
    private var activeStopService: (() -> Unit)? = null

    fun acquire(
        requestId: String,
        cancellation: AtomicBoolean,
        startService: (String) -> Unit,
        acquireProjection: () -> TProjection?,
        releaseOrphanProjection: (TProjection) -> Unit,
        onServiceUnexpectedStop: () -> Unit,
    ): ForegroundProjectionLease<TProjection> {
        if (isMainThread()) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED,
                message = "Android screen capture must start off the main thread.",
            )
        }
        if (cancellation.get()) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.HOST_DETACHED,
                message = "The Android host detached before screen capture could start.",
            )
        }

        val request = PendingRequest(requestId, acquireProjection, onServiceUnexpectedStop)
        synchronized(lock) {
            if (pending != null || activeRequestId != null) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.LIVE_CAPTURE_IN_PROGRESS,
                    message = "Another live capture foreground service is already active.",
                )
            }
            pending = request
        }

        try {
            startService(requestId)
        } catch (error: Throwable) {
            synchronized(lock) {
                if (pending === request) pending = null
            }
            if (error is HostBridgeException) throw error
            throw HostBridgeException(
                code = AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED,
                message = "Android could not start the screen-capture foreground service.",
                cause = error,
            )
        }

        val completed =
            try {
                request.latch.await(timeoutMillis, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                false
            }

        var orphanProjection: TProjection? = null
        var stopIfOrphaned: (() -> Unit)? = null
        var failure: Throwable? = null
        var explicitlyCancelled = false
        var timedOut = false

        synchronized(lock) {
            if (pending === request) {
                pending = null
            }
            val acquired = request.projection
            val stopAction = request.stopService
            failure = request.failure
            explicitlyCancelled = cancellation.get() || request.explicitlyCancelled
            if (explicitlyCancelled) {
                request.cancelled = true
                orphanProjection = acquired
                stopIfOrphaned = stopAction
                clearActiveLocked(requestId)
            } else if (!completed) {
                timedOut = true
                request.cancelled = true
                orphanProjection = acquired
                stopIfOrphaned = stopAction
                clearActiveLocked(requestId)
            } else if (failure == null && acquired != null && stopAction != null) {
                activeRequestId = requestId
                activeUnexpectedStop = onServiceUnexpectedStop
                activeStopService = stopAction
                return Lease(requestId, acquired, this)
            } else {
                orphanProjection = acquired
                stopIfOrphaned = stopAction
                clearActiveLocked(requestId)
            }
        }

        orphanProjection?.let { runCatching { releaseOrphanProjection(it) } }
        stopIfOrphaned?.let { runCatching { it() } }

        if (explicitlyCancelled) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.HOST_DETACHED,
                message = "The Android host detached before screen capture could start.",
            )
        }
        if (timedOut) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED,
                message = "Timed out waiting for the screen-capture foreground service.",
            )
        }
        val recordedFailure = failure
        if (recordedFailure != null) {
            if (recordedFailure is HostBridgeException) throw recordedFailure
            if (recordedFailure is SecurityException) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.PERMISSION_DENIED,
                    message = "Screen-capture permission was denied by Android.",
                    cause = recordedFailure,
                )
            }
            throw HostBridgeException(
                code = AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED,
                message = "Android could not start screen capture.",
                cause = recordedFailure,
            )
        }
        throw HostBridgeException(
            code = AndroidMediaErrorCode.PERMISSION_DENIED,
            message = "Android did not return a MediaProjection session.",
        )
    }

    fun cancelPending(requestId: String) {
        synchronized(lock) {
            val current = pending
            if (current != null && current.requestId == requestId) {
                current.explicitlyCancelled = true
                current.cancelled = true
                pending = null
                current.latch.countDown()
            }
        }
    }

    fun onServiceStarted(
        requestId: String?,
        enterForeground: () -> Unit,
        stopService: () -> Unit,
        releaseOrphanProjection: (TProjection) -> Unit,
    ): Boolean {
        // Always satisfy Android's startForegroundService() contract before inspecting
        // or aborting the request, even if the caller already timed out or detached.
        try {
            enterForeground()
        } catch (error: Throwable) {
            var latchToRelease: CountDownLatch? = null
            synchronized(lock) {
                val current = pending
                if (current != null && requestId != null && current.requestId == requestId) {
                    current.failure = error
                    if (pending === current) pending = null
                    latchToRelease = current.latch
                }
            }
            runCatching { stopService() }
            latchToRelease?.countDown()
            return false
        }

        val request =
            synchronized(lock) {
                val current = pending
                if (
                    current == null ||
                        requestId == null ||
                        current.requestId != requestId ||
                        current.cancelled
                ) {
                    null
                } else {
                    current
                }
            }

        if (request == null) {
            runCatching { stopService() }
            return false
        }

        var acquired: TProjection? = null
        var failure: Throwable? = null
        try {
            acquired = request.acquireProjection()
        } catch (error: Throwable) {
            failure = error
        }

        var orphanProjection: TProjection? = null
        var shouldStopService = false
        var latchToRelease: CountDownLatch? = null
        var accepted = false
        synchronized(lock) {
            if (pending !== request || request.cancelled) {
                orphanProjection = acquired
                shouldStopService = true
                if (pending === request) pending = null
            } else if (failure != null || acquired == null) {
                request.failure = failure
                shouldStopService = true
                if (pending === request) pending = null
                latchToRelease = request.latch
            } else {
                request.projection = acquired
                request.stopService = stopService
                activeRequestId = request.requestId
                activeUnexpectedStop = request.onServiceUnexpectedStop
                activeStopService = stopService
                latchToRelease = request.latch
                accepted = true
            }
        }

        orphanProjection?.let { runCatching { releaseOrphanProjection(it) } }
        if (shouldStopService) {
            runCatching { stopService() }
        }
        latchToRelease?.countDown()
        return accepted
    }

    fun onServiceDestroyed(requestId: String?) {
        val callback =
            synchronized(lock) {
                val current = pending
                if (current != null && requestId != null && current.requestId == requestId) {
                    current.cancelled = true
                    current.failure =
                        HostBridgeException(
                            code = AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED,
                            message = "The screen-capture foreground service stopped unexpectedly.",
                        )
                    pending = null
                    current.latch.countDown()
                }
                if (requestId != null && activeRequestId == requestId) {
                    val stopCallback = activeUnexpectedStop
                    clearActiveLocked(requestId)
                    stopCallback
                } else {
                    null
                }
            }
        callback?.invoke()
    }

    internal fun isActive(requestId: String): Boolean =
        synchronized(lock) { activeRequestId == requestId }

    internal fun stopLease(requestId: String) {
        val stopAction =
            synchronized(lock) {
                if (activeRequestId != requestId) {
                    null
                } else {
                    val action = activeStopService
                    clearActiveLocked(requestId)
                    action
                }
            }
        stopAction?.let { runCatching { it() } }
    }

    private fun clearActiveLocked(requestId: String) {
        if (activeRequestId == requestId) {
            activeRequestId = null
            activeUnexpectedStop = null
            activeStopService = null
        }
    }

    private class PendingRequest<TProjection : Any>(
        val requestId: String,
        val acquireProjection: () -> TProjection?,
        val onServiceUnexpectedStop: () -> Unit,
    ) {
        val latch = CountDownLatch(1)
        var cancelled = false
        var explicitlyCancelled = false
        var projection: TProjection? = null
        var stopService: (() -> Unit)? = null
        var failure: Throwable? = null
    }

    private class Lease<TProjection : Any>(
        private val requestId: String,
        override val projection: TProjection,
        private val coordinator: MediaProjectionForegroundCoordinator<TProjection>,
    ) : ForegroundProjectionLease<TProjection> {
        override fun isActive(): Boolean = coordinator.isActive(requestId)

        override fun stopService() {
            coordinator.stopLease(requestId)
        }
    }

    companion object {
        const val DEFAULT_FOREGROUND_TIMEOUT_MILLIS = 5_000L
    }
}

/**
 * Foreground service of type `mediaProjection` that keeps Android 10–15+ live
 * capture compliant by entering foreground state before calling
 * `MediaProjectionManager.getMediaProjection()`.
 */
class MediaProjectionForegroundService : Service() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var currentRequestId: String? = null
    private var inForeground = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val requestId = intent?.getStringExtra(EXTRA_REQUEST_ID)
        val previousRequestId = currentRequestId
        val accepted =
            coordinator.onServiceStarted(
                requestId = requestId,
                enterForeground = { enterForeground() },
                stopService = { stopForegroundAndSelf(requestId, startId) },
                releaseOrphanProjection = { projection -> runCatching { projection.stop() } },
            )
        if (accepted) {
            currentRequestId = requestId
        } else if (previousRequestId != null && coordinator.isActive(previousRequestId)) {
            currentRequestId = previousRequestId
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        val activeId = currentRequestId
        currentRequestId = null
        if (inForeground) {
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            inForeground = false
        }
        coordinator.onServiceDestroyed(activeId)
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        val activeId = currentRequestId
        currentRequestId = null
        inForeground = false
        coordinator.onServiceDestroyed(activeId)
        super.onDestroy()
    }

    private fun enterForeground() {
        ensureNotificationChannel()
        val notification = buildCaptureNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        inForeground = true
    }

    private fun stopForegroundAndSelf(requestId: String?, startId: Int) {
        val cleanup = Runnable {
            if (requestId != null && currentRequestId != null && currentRequestId != requestId) {
                return@Runnable
            }
            if (inForeground) {
                ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
                inForeground = false
            }
            if (requestId == null || currentRequestId == requestId) {
                currentRequestId = null
            }
            stopSelfResult(startId)
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            cleanup.run()
        } else {
            mainHandler.post(cleanup)
        }
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val channel =
            NotificationChannel(
                CHANNEL_ID,
                CHANNEL_NAME,
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Active while Stitcher records the screen locally."
                setShowBadge(false)
            }
        manager.createNotificationChannel(channel)
    }

    private fun buildCaptureNotification(): Notification =
        NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_screen_capture)
            .setContentTitle("Screen capture active")
            .setContentText("Recording the selected screen locally.")
            .setOngoing(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()

    internal companion object {
        const val CHANNEL_ID = "stitcher_live_capture"
        private const val CHANNEL_NAME = "Live screen capture"
        private const val NOTIFICATION_ID = 7_426
        private const val EXTRA_REQUEST_ID = "com.stitcher.stitcher.extra.CAPTURE_REQUEST_ID"

        private val coordinator = MediaProjectionForegroundCoordinator<MediaProjection>()

        fun acquireProjection(
            context: Context,
            requestId: String,
            resultCode: Int,
            resultData: Intent,
            cancellation: AtomicBoolean,
            onServiceUnexpectedStop: () -> Unit,
        ): ForegroundProjectionLease<MediaProjection> {
            val appContext = context.applicationContext
            val manager =
                appContext.getSystemService(Context.MEDIA_PROJECTION_SERVICE)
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
            return coordinator.acquire(
                requestId = requestId,
                cancellation = cancellation,
                startService = { id ->
                    val intent =
                        Intent(appContext, MediaProjectionForegroundService::class.java).apply {
                            putExtra(EXTRA_REQUEST_ID, id)
                        }
                    ContextCompat.startForegroundService(appContext, intent)
                },
                acquireProjection = { manager.getMediaProjection(resultCode, resultData) },
                releaseOrphanProjection = { projection -> runCatching { projection.stop() } },
                onServiceUnexpectedStop = onServiceUnexpectedStop,
            )
        }

        fun cancelPending(requestId: String) {
            coordinator.cancelPending(requestId)
        }
    }
}
