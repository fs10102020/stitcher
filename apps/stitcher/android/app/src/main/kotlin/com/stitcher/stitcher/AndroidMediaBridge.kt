package com.stitcher.stitcher

import android.Manifest
import android.app.Activity
import android.content.ClipData
import android.content.ContentResolver
import android.content.Intent
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.DocumentsContract
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import org.json.JSONArray
import org.json.JSONObject

internal class HostBridgeException(
    val code: String,
    override val message: String,
    val details: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null,
) : RuntimeException(message, cause)

/**
 * Foreground-only Android host integration. Full-resolution image bytes stay in
 * files and are never serialized over the Flutter channel.
 */
internal class AndroidMediaBridge(private val activity: MainActivity) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val normalizer = MediaAssetNormalizer(activity.applicationContext)
    private val mediaStore = AndroidMediaStore(activity.applicationContext)
    private val safExporter = AndroidSafExporter(activity.applicationContext)
    private val videoFrameExtractor = VideoFrameExtractor(activity.applicationContext)
    private val screenCapture = AndroidScreenCapture(activity)
    private val preferences =
        activity.getSharedPreferences("android_media_bridge", Activity.MODE_PRIVATE)
    private val pendingSharedAssets = loadPendingSharedAssets()
    private val inFlightSharedIntents = ConcurrentHashMap.newKeySet<String>()

    private var channel: MethodChannel? = null
    private var isForeground = false
    private var observerRegistered = false
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingLegacyExportPermissionResult: MethodChannel.Result? = null
    private var pendingDeletion: PendingDeletion? = null
    private var pendingSlicedExportTree: MethodChannel.Result? = null
    private var pendingScreenCaptureResult: MethodChannel.Result? = null
    private var pendingScreenCaptureOptions: AndroidScreenCapture.Options? = null
    private var disposed = false

    private val mediaObserver =
        object : ContentObserver(mainHandler) {
            override fun onChange(selfChange: Boolean, uri: Uri?) {
                scheduleMediaStoreChanged()
            }
        }
    private val mediaChangeNotification =
        Runnable {
            if (isForeground && !disposed) {
                emitHostEvent(
                    "mediaStoreChanged",
                    mapOf(
                        "observedAtEpochMillis" to System.currentTimeMillis(),
                        "foregroundOnly" to true,
                    ),
                )
            }
        }

    fun attach(flutterEngine: FlutterEngine) {
        channel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME).also {
                it.setMethodCallHandler(::onMethodCall)
            }
        ioExecutor.execute {
            val pendingPaths = synchronized(pendingSharedAssets) {
                pendingSharedAssets.mapNotNull { it["localPath"] as? String }.toSet()
            }
            CacheRetention.pruneExpiredFiles(
                File(activity.cacheDir, "normalized"),
                NORMALIZED_CACHE_TTL_MILLIS,
                protectedPaths = pendingPaths,
            )
            CacheRetention.pruneExpiredFiles(
                File(activity.cacheDir, "shared-outbound"),
                OUTBOUND_CACHE_TTL_MILLIS,
            )
            CacheRetention.pruneExpiredFiles(
                File(activity.cacheDir, "stitcher_sliced_exports"),
                SLICED_EXPORT_CACHE_TTL_MILLIS,
            )
            CacheRetention.pruneExpiredFiles(
                File(activity.cacheDir, "live-captures"),
                NORMALIZED_CACHE_TTL_MILLIS,
            )
            CacheRetention.pruneExpiredFiles(
                File(activity.cacheDir, "stitcher_exports"),
                NORMALIZED_CACHE_TTL_MILLIS,
            )
        }
    }

    fun handleIncomingIntent(intent: Intent?) {
        if (intent == null || intent.getBooleanExtra(EXTRA_ALREADY_HANDLED, false)) return
        if (intent.action !in setOf(Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE)) return
        val boundedUris = boundSharedUris(extractSharedUris(intent), MAX_SHARED_IMAGES)
        val uris = boundedUris.accepted
        val overflowCount = boundedUris.overflowCount
        if (uris.isEmpty()) return

        // URI grants can be short-lived, so stream them into app cache now.
        // In-flight dedupe is process-local: mutating the launch Intent before
        // durable commit would make an OS-restored Intent look consumed after
        // a process death. The persisted handled marker is set only on success.
        val intakeKey = "${intent.action}\u0000${uris.joinToString("\u0000")}"
        if (!inFlightSharedIntents.add(intakeKey)) return
        try {
            ioExecutor.execute {
                val accepted = mutableListOf<Map<String, Any?>>()
                val rejected = mutableListOf<Map<String, Any?>>()
                try {
                    for (uri in uris) {
                        try {
                            accepted += normalizer.normalize(uri, "shared-intake")
                        } catch (error: Throwable) {
                            rejected +=
                                mapOf(
                                    "reference" to uri.toString(),
                                    "code" to
                                        ((error as? HostBridgeException)?.code
                                            ?: AndroidMediaErrorCode.UNSUPPORTED_IMAGE_DATA),
                                    "message" to
                                        (error.message ?: "The shared image could not be read."),
                                )
                        }
                    }
                    val supersededPaths = mutableListOf<String>()
                    synchronized(pendingSharedAssets) {
                        // Persist a candidate snapshot before publishing it to
                        // memory or deleting superseded files. A failed commit
                        // therefore leaves the last durable queue untouched.
                        val candidate = pendingSharedAssets.toMutableList()
                        for (asset in accepted) {
                            val id = asset["id"]
                            val newPath = asset["localPath"] as? String
                            supersededPaths +=
                                candidate
                                    .filter { it["id"] == id }
                                    .mapNotNull { it["localPath"] as? String }
                                    .filter { it != newPath }
                            candidate.removeAll { it["id"] == id }
                            candidate += asset
                        }
                        persistPendingSharedAssetsLocked(candidate)
                        pendingSharedAssets.clear()
                        pendingSharedAssets.addAll(candidate)
                    }
                    supersededPaths.forEach { deleteNormalizedAsset(it) }
                    mainHandler.post {
                        intent.putExtra(EXTRA_ALREADY_HANDLED, true)
                        emitHostEvent(
                            "sharedImagesAvailable",
                            mapOf(
                                "acceptedCount" to accepted.size,
                                "rejectedCount" to rejected.size,
                                "rejected" to rejected,
                                "overflowCount" to overflowCount,
                                "errorCode" to
                                    if (overflowCount > 0) {
                                        AndroidMediaErrorCode.SHARED_IMAGES_LIMIT_EXCEEDED
                                    } else {
                                        null
                                    },
                            ),
                        )
                    }
                } catch (error: Throwable) {
                    val protectedPaths = synchronized(pendingSharedAssets) {
                        pendingSharedAssets.mapNotNull { it["localPath"] as? String }.toSet()
                    }
                    accepted
                        .mapNotNull { it["localPath"] as? String }
                        .filterNot(protectedPaths::contains)
                        .forEach { deleteNormalizedAsset(it) }
                    mainHandler.post {
                        emitHostEvent(
                            "sharedImagesAvailable",
                            mapOf(
                                "acceptedCount" to 0,
                                "rejectedCount" to rejected.size,
                                "rejected" to rejected,
                                "overflowCount" to overflowCount,
                                "errorCode" to
                                    ((error as? HostBridgeException)?.code
                                        ?: AndroidMediaErrorCode.CACHE_UNAVAILABLE),
                                "errorMessage" to
                                    (error.message
                                        ?: "The shared images could not be saved for import."),
                            ),
                        )
                    }
                } finally {
                    inFlightSharedIntents.remove(intakeKey)
                }
            }
        } catch (error: Throwable) {
            inFlightSharedIntents.remove(intakeKey)
            mainHandler.post {
                emitHostEvent(
                    "sharedImagesAvailable",
                    mapOf(
                        "acceptedCount" to 0,
                        "rejectedCount" to overflowCount,
                        "overflowCount" to overflowCount,
                        "errorCode" to AndroidMediaErrorCode.CACHE_UNAVAILABLE,
                        "errorMessage" to
                            (error.message ?: "The shared images could not be scheduled for import."),
                    ),
                )
            }
        }
    }

    fun onForeground() {
        isForeground = true
        registerMediaObserver()
        // Screenshots captured or access narrowed while the app was
        // backgrounded produced no notifications; invalidate discovery state
        // so Flutter refreshes the recent-screenshot view on return.
        emitHostEvent("mediaStoreChanged", mapOf("source" to "foreground"))
    }

    fun onBackground() {
        isForeground = false
        mainHandler.removeCallbacks(mediaChangeNotification)
        unregisterMediaObserver()
    }

    fun onRequestPermissionsResult(requestCode: Int): Boolean {
        if (requestCode == REQUEST_MEDIA_PERMISSION) {
            val result = pendingPermissionResult ?: return true
            pendingPermissionResult = null
            result.success(photoAccessPayload())
            return true
        }
        if (requestCode == REQUEST_LEGACY_EXPORT_PERMISSION) {
            val result = pendingLegacyExportPermissionResult ?: return true
            pendingLegacyExportPermissionResult = null
            result.success(legacyExportPermissionPayload())
            return true
        }
        return false
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == REQUEST_DELETE_MEDIA) {
            val deletion = pendingDeletion ?: return true
            pendingDeletion = null
            deletion.result.success(
                mapOf(
                    "approved" to (resultCode == Activity.RESULT_OK),
                    "action" to deletion.action,
                    "count" to deletion.count,
                ),
            )
            return true
        }
        if (requestCode == REQUEST_SCREEN_CAPTURE) {
            val result = pendingScreenCaptureResult ?: return true
            val options = pendingScreenCaptureOptions
            pendingScreenCaptureResult = null
            pendingScreenCaptureOptions = null
            val captureData = data
            if (resultCode != Activity.RESULT_OK || captureData == null || options == null) {
                result.error(
                    AndroidMediaErrorCode.PERMISSION_DENIED,
                    "Screen-capture permission was not granted.",
                    errorDetails("startScreenCapture", recoverable = true),
                )
                return true
            }
            ioExecutor.execute {
                try {
                    val capture = screenCapture.start(resultCode, captureData, options)
                    mainHandler.post { result.success(capture) }
                } catch (error: Throwable) {
                    mainHandler.post { deliverError("startScreenCapture", result, error) }
                }
            }
            return true
        }
        if (requestCode == REQUEST_SLICED_EXPORT_TREE) {
            val result = pendingSlicedExportTree ?: return true
            pendingSlicedExportTree = null
            val uri = data?.data
            if (resultCode != Activity.RESULT_OK || uri == null) {
                result.success(null)
                return true
            }
            if (
                uri.scheme != ContentResolver.SCHEME_CONTENT ||
                    !DocumentsContract.isTreeUri(uri) ||
                    data.flags and Intent.FLAG_GRANT_WRITE_URI_PERMISSION == 0
            ) {
                result.error(
                    AndroidMediaErrorCode.PERMISSION_DENIED,
                    "The selected folder did not grant writable SAF access.",
                    errorDetails("selectSlicedExportTree", recoverable = true),
                )
                return true
            }
            result.success(mapOf("treeUri" to uri.toString()))
            return true
        }
        return false
    }

    fun dispose() {
        disposed = true
        onBackground()
        pendingPermissionResult?.error(
            AndroidMediaErrorCode.HOST_DETACHED,
            "The Android host detached before the permission request completed.",
            errorDetails("requestPhotoAccess", recoverable = true),
        )
        pendingLegacyExportPermissionResult?.error(
            AndroidMediaErrorCode.HOST_DETACHED,
            "The Android host detached before the legacy export permission request completed.",
            errorDetails("ensureLegacyExportPermission", recoverable = true),
        )
        pendingDeletion?.result?.error(
            AndroidMediaErrorCode.HOST_DETACHED,
            "The Android host detached before the deletion request completed.",
            errorDetails("requestDeleteOriginals", recoverable = true),
        )
        pendingSlicedExportTree?.error(
            AndroidMediaErrorCode.HOST_DETACHED,
            "The Android host detached before folder selection completed.",
            errorDetails("selectSlicedExportTree", recoverable = true),
        )
        pendingPermissionResult = null
        pendingLegacyExportPermissionResult = null
        pendingDeletion = null
        pendingSlicedExportTree = null
        pendingScreenCaptureResult?.error(
            AndroidMediaErrorCode.HOST_DETACHED,
            "The Android host detached before screen capture permission completed.",
            errorDetails("startScreenCapture", recoverable = true),
        )
        pendingScreenCaptureResult = null
        pendingScreenCaptureOptions = null
        screenCapture.dispose()
        channel?.setMethodCallHandler(null)
        channel = null
        ioExecutor.shutdown()
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "getCapabilities" -> result.success(capabilitiesPayload())
                "getIntegrationTestState" -> getIntegrationTestState(call, result)
                "requestPhotoAccess" -> requestPhotoAccess(result)
                "ensureLegacyExportPermission" -> ensureLegacyExportPermission(result)
                "persistUriPermissions" -> persistUriPermissions(call, result)
                "getPendingSharedImages" -> getPendingSharedImages(call, result)
                "acknowledgeSharedImages" -> acknowledgeSharedImages(call, result)
                "queryRecentScreenshots" -> queryRecentScreenshots(call, result)
                "extractVideoFrames" -> extractVideoFrames(call, result)
                "cancelVideoFrameExtraction" -> cancelVideoFrameExtraction(call, result)
                "startScreenCapture" -> startScreenCapture(call, result)
                "stopScreenCapture" -> stopScreenCapture(call, result)
                "cancelScreenCapture" -> cancelScreenCapture(call, result)
                "saveExport" -> saveExport(call, result)
                "selectSlicedExportTree" -> selectSlicedExportTree(result)
                "publishSlicedExport" -> publishSlicedExport(call, result)
                "discardSlicedExport" -> discardSlicedExport(call, result)
                "shareFiles" -> shareFiles(call, result)
                "requestDeleteOriginals" -> requestDeleteOriginals(call, result)
                "releaseTemporaryAssets" -> releaseTemporaryAssets(call, result)
                else -> result.notImplemented()
            }
        } catch (error: Throwable) {
            deliverError(call.method, result, error)
        }
    }

    private fun capabilitiesPayload(): Map<String, Any?> =
        linkedMapOf(
            "contractVersion" to CONTRACT_VERSION,
            "sdkInt" to Build.VERSION.SDK_INT,
            "foregroundOnly" to true,
            "canDiscoverScreenshots" to true,
            "canReceiveSharedImages" to true,
            "canImportVideo" to true,
            "canLiveCapture" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP),
            "liveCaptureForegroundOnly" to true,
            "liveCaptureAudio" to false,
            "canSaveToMediaStore" to true,
            "requiresLegacyExportPermission" to
                (Build.VERSION.SDK_INT <= Build.VERSION_CODES.P),
            "legacyExportPermission" to legacyExportPermissionState(),
            "canExportSlicedImages" to true,
            "canShareFiles" to true,
            "canDeleteOriginalAssets" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R),
            "supportsBatchDeleteConsent" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R),
            "supportsLimitedPhotoAccess" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE),
            "requiredPhotoPermissions" to requiredPhotoPermissions().toList(),
            "photoAccess" to photoAccessState(),
        )

    private fun photoAccessPayload(): Map<String, Any?> =
        mapOf(
            "state" to photoAccessState(),
            "sdkInt" to Build.VERSION.SDK_INT,
            "requiredPermissions" to requiredPhotoPermissions().toList(),
        )

    /**
     * Read-only evidence seam for the external emulator journey. It exposes no
     * image bytes and is unavailable unless both the package is debuggable and
     * the caller presents the build-scoped token supplied by the test target.
     */
    private fun getIntegrationTestState(call: MethodCall, result: MethodChannel.Result) {
        if (!isDebuggableApp()) {
            result.notImplemented()
            return
        }
        val token = arguments(call)["token"] as? String
        if (token != INTEGRATION_TEST_TOKEN) {
            result.error(
                AndroidMediaErrorCode.PERMISSION_DENIED,
                "Android integration-test evidence is not authorized.",
                errorDetails("getIntegrationTestState", recoverable = false),
            )
            return
        }
        val operation = arguments(call)["operation"] as? String
        when (operation) {
            "contract" ->
                result.success(
                    mapOf(
                        "contractVersion" to CONTRACT_VERSION,
                        "sdkInt" to Build.VERSION.SDK_INT,
                        "photoAccess" to photoAccessState(),
                    ),
                )
            "memory" -> sampleIntegrationMemory(call, result)
            "sharedQueue" ->
                runIo("getIntegrationTestState", result) {
                    synchronized(pendingSharedAssets) {
                        mapOf(
                            "count" to pendingSharedAssets.size,
                            "localPaths" to
                                pendingSharedAssets.mapNotNull { it["localPath"] as? String },
                        )
                    }
                }
            "mediaStore" -> queryIntegrationTestMediaStore(call, result)
            else ->
                result.error(
                    AndroidMediaErrorCode.INVALID_ARGUMENTS,
                    "A supported integration-test evidence operation is required.",
                    errorDetails("getIntegrationTestState", recoverable = false),
                )
        }
    }

    private fun sampleIntegrationMemory(call: MethodCall, result: MethodChannel.Result) {
        val args = arguments(call)
        val workload = (args["workload"] as? String)?.trim()
        val phase = (args["phase"] as? String)?.trim()
        val sampleIndex = (args["sampleIndex"] as? Number)?.toLong()
        if (
            workload.isNullOrEmpty() || workload.length > 64 ||
                phase.isNullOrEmpty() || phase.length > 64 ||
                sampleIndex == null || sampleIndex !in 0L..1_000L
        ) {
            result.error(
                AndroidMediaErrorCode.INVALID_ARGUMENTS,
                "Memory evidence requires bounded workload, phase, and sampleIndex.",
                errorDetails("getIntegrationTestState", recoverable = false),
            )
            return
        }
        // Keep this synchronous. A sampler may be called while the single
        // native I/O executor is busy decoding a recording; queuing the sample
        // behind that job would silently turn a time series into two endpoints.
        result.success(
            AndroidMemoryEvidence.sample(
                activity,
                workload,
                phase,
                sampleIndex.toInt(),
            ),
        )
    }

    private fun queryIntegrationTestMediaStore(call: MethodCall, result: MethodChannel.Result) {
        val rawUri = arguments(call)["uri"] as? String
        val uri = rawUri?.let(Uri::parse)
        if (
            uri == null ||
                uri.scheme != ContentResolver.SCHEME_CONTENT ||
                uri.authority != MediaStore.AUTHORITY ||
                uri.lastPathSegment?.toLongOrNull() == null
        ) {
            result.error(
                AndroidMediaErrorCode.INVALID_MEDIA_REFERENCE,
                "A MediaStore item URI is required for integration evidence.",
                errorDetails("getIntegrationTestState", recoverable = false),
            )
            return
        }
        runIo("getIntegrationTestState", result) {
            val projection =
                buildList {
                    add(MediaStore.MediaColumns.DISPLAY_NAME)
                    add(MediaStore.MediaColumns.MIME_TYPE)
                    add(MediaStore.MediaColumns.SIZE)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        add(MediaStore.MediaColumns.IS_PENDING)
                    }
                }.toTypedArray()
            activity.contentResolver.query(uri, projection, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null
                val displayName =
                    cursor.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
                        .takeIf { it >= 0 }
                        ?.let(cursor::getString)
                val mimeType =
                    cursor.getColumnIndex(MediaStore.MediaColumns.MIME_TYPE)
                        .takeIf { it >= 0 }
                        ?.let(cursor::getString)
                val byteLength =
                    cursor.getColumnIndex(MediaStore.MediaColumns.SIZE)
                        .takeIf { it >= 0 }
                        ?.let(cursor::getLong)
                val isPending =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        cursor.getColumnIndex(MediaStore.MediaColumns.IS_PENDING)
                            .takeIf { it >= 0 }
                            ?.let(cursor::getInt)
                    } else {
                        0
                    }
                mapOf(
                    "exists" to true,
                    "uri" to uri.toString(),
                    "displayName" to displayName,
                    "mimeType" to mimeType,
                    "byteLength" to byteLength,
                    "isPending" to isPending,
                )
            } ?: mapOf("exists" to false, "uri" to uri.toString())
        }
    }

    private fun isDebuggableApp(): Boolean =
        activity.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0

    private fun photoAccessState(): String {
        val fullPermission =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                Manifest.permission.READ_MEDIA_IMAGES
            } else {
                Manifest.permission.READ_EXTERNAL_STORAGE
            }
        if (
            ContextCompat.checkSelfPermission(activity, fullPermission) ==
                PackageManager.PERMISSION_GRANTED
        ) {
            return "full"
        }
        if (
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
                ContextCompat.checkSelfPermission(
                    activity,
                    Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
                ) == PackageManager.PERMISSION_GRANTED
        ) {
            return "limited"
        }
        return if (preferences.getBoolean(PREFERENCE_PERMISSION_REQUESTED, false)) {
            "denied"
        } else {
            "notDetermined"
        }
    }

    private fun requiredPhotoPermissions(): Array<String> =
        when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE ->
                arrayOf(
                    Manifest.permission.READ_MEDIA_IMAGES,
                    Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
                )
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU ->
                arrayOf(Manifest.permission.READ_MEDIA_IMAGES)
            else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }

    private fun requestPhotoAccess(result: MethodChannel.Result) {
        if (pendingPermissionResult != null) {
            result.error(
                AndroidMediaErrorCode.PERMISSION_REQUEST_IN_PROGRESS,
                "A media permission request is already open.",
                errorDetails("requestPhotoAccess", recoverable = true),
            )
            return
        }
        if (photoAccessState() in setOf("full", "limited")) {
            result.success(photoAccessPayload())
            return
        }
        pendingPermissionResult = result
        preferences.edit().putBoolean(PREFERENCE_PERMISSION_REQUESTED, true).apply()
        ActivityCompat.requestPermissions(
            activity,
            requiredPhotoPermissions(),
            REQUEST_MEDIA_PERMISSION,
        )
    }

    /**
     * API <= 28 writes through MediaStore still require WRITE_EXTERNAL_STORAGE.
     * The permission is requested at export destination time (never at
     * startup) so users only see the prompt when they actually save.
     */
    private fun legacyExportPermissionState(): String {
        if (Build.VERSION.SDK_INT > Build.VERSION_CODES.P) return "notRequired"
        val granted =
            ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.WRITE_EXTERNAL_STORAGE,
            ) == PackageManager.PERMISSION_GRANTED
        if (granted) return "granted"
        return if (preferences.getBoolean(PREFERENCE_LEGACY_EXPORT_REQUESTED, false)) {
            "denied"
        } else {
            "notDetermined"
        }
    }

    private fun legacyExportPermissionPayload(): Map<String, Any?> =
        mapOf(
            "state" to legacyExportPermissionState(),
            "sdkInt" to Build.VERSION.SDK_INT,
            "requiredPermission" to Manifest.permission.WRITE_EXTERNAL_STORAGE,
        )

    private fun ensureLegacyExportPermission(result: MethodChannel.Result) {
        val state = legacyExportPermissionState()
        if (state == "notRequired" || state == "granted") {
            result.success(legacyExportPermissionPayload())
            return
        }
        if (pendingPermissionResult != null || pendingLegacyExportPermissionResult != null) {
            result.error(
                AndroidMediaErrorCode.PERMISSION_REQUEST_IN_PROGRESS,
                "A permission request is already open.",
                errorDetails("ensureLegacyExportPermission", recoverable = true),
            )
            return
        }
        pendingLegacyExportPermissionResult = result
        preferences
            .edit()
            .putBoolean(PREFERENCE_LEGACY_EXPORT_REQUESTED, true)
            .apply()
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
            REQUEST_LEGACY_EXPORT_PERMISSION,
        )
    }

    private fun getPendingSharedImages(call: MethodCall, result: MethodChannel.Result) {
        val consume = arguments(call)["consume"] as? Boolean ?: false
        // The single-thread queue guarantees all share-intent copies scheduled
        // before this call finish before the queue is read.
        runIo("getPendingSharedImages", result) {
            synchronized(pendingSharedAssets) {
                val assets = pendingSharedAssets.toList()
                if (consume) {
                    persistPendingSharedAssetsLocked(emptyList())
                    pendingSharedAssets.clear()
                }
                assets
            }
        }
    }

    private fun acknowledgeSharedImages(call: MethodCall, result: MethodChannel.Result) {
        val localPaths = stringList(arguments(call), "localPaths").toSet()
        if (localPaths.isEmpty()) {
            result.error(
                AndroidMediaErrorCode.INVALID_ARGUMENTS,
                "At least one normalized shared-image path is required.",
                errorDetails("acknowledgeSharedImages", recoverable = true),
            )
            return
        }
        runIo("acknowledgeSharedImages", result) {
            synchronized(pendingSharedAssets) {
                val before = pendingSharedAssets.size
                val candidate = pendingSharedAssets.filterNot { asset ->
                    (asset["localPath"] as? String)?.let(localPaths::contains) == true
                }
                persistPendingSharedAssetsLocked(candidate)
                pendingSharedAssets.clear()
                pendingSharedAssets.addAll(candidate)
                mapOf(
                    "acknowledgedCount" to (before - pendingSharedAssets.size),
                    "remainingCount" to pendingSharedAssets.size,
                )
            }
        }
    }

    private fun persistUriPermissions(call: MethodCall, result: MethodChannel.Result) {
        val uris = stringList(arguments(call), "uris").distinct()
        if (uris.isEmpty()) {
            result.error(
                AndroidMediaErrorCode.INVALID_ARGUMENTS,
                "At least one picker URI is required.",
                errorDetails("persistUriPermissions", recoverable = true),
            )
            return
        }
        runIo("persistUriPermissions", result) {
            var persistedCount = 0
            var rejectedCount = 0
            for (rawUri in uris) {
                val uri = Uri.parse(rawUri)
                if (uri.scheme != ContentResolver.SCHEME_CONTENT) {
                    rejectedCount += 1
                    continue
                }
                try {
                    activity.contentResolver.takePersistableUriPermission(
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION,
                    )
                    persistedCount += 1
                } catch (_: SecurityException) {
                    // Some picker providers grant only a one-shot stream. The
                    // selected local path remains usable for this import.
                    rejectedCount += 1
                } catch (_: UnsupportedOperationException) {
                    rejectedCount += 1
                } catch (_: IllegalArgumentException) {
                    rejectedCount += 1
                }
            }
            mapOf(
                "requestedCount" to uris.size,
                "persistedCount" to persistedCount,
                "rejectedCount" to rejectedCount,
                "warningCode" to
                    if (rejectedCount > 0) {
                        AndroidMediaErrorCode.PERSIST_URI_PERMISSION_FAILED
                    } else {
                        null
                    },
            )
        }
    }

    private fun queryRecentScreenshots(call: MethodCall, result: MethodChannel.Result) {
        val access = photoAccessState()
        if (access !in setOf("full", "limited")) {
            result.error(
                AndroidMediaErrorCode.PERMISSION_REQUIRED,
                "Photo access is required to discover recent screenshots.",
                errorDetails(
                    "queryRecentScreenshots",
                    recoverable = true,
                    extra = mapOf(
                        "photoAccess" to access,
                        "requiredPermissions" to requiredPhotoPermissions().toList(),
                    ),
                ),
            )
            return
        }
        val args = arguments(call)
        val limit = ((args["limit"] as? Number)?.toInt() ?: 20).coerceIn(1, 100)
        val since =
            (args["sinceEpochMillis"] as? Number)?.toLong()
                ?: (System.currentTimeMillis() - DEFAULT_RECENT_WINDOW_MILLIS)
        runIo("queryRecentScreenshots", result) {
            val rows = mediaStore.queryRecentScreenshots(limit, since.coerceAtLeast(0L))
            val seenIds = mutableSetOf<String>()
            val assets = mutableListOf<Map<String, Any?>>()
            val skipped = mutableListOf<Map<String, Any?>>()
            for (row in rows) {
                try {
                    val asset =
                        normalizer.normalize(
                            row.uri,
                            "media-store",
                            MediaAssetHints(
                                displayName = row.displayName,
                                mimeType = row.mimeType,
                                byteLength = row.byteLength,
                                capturedAtEpochMillis = row.capturedAtEpochMillis,
                                width = row.width,
                                height = row.height,
                                orientationDegrees = row.orientationDegrees,
                                bucketName = row.bucketName,
                                relativePath = row.relativePath,
                            ),
                        )
                    // Byte-identical screenshots (e.g. a duplicated capture)
                    // share a content-hash id; the grouping engine rejects
                    // duplicate ids, so present only the first row.
                    val id = asset["id"] as? String
                    if (id != null && !seenIds.add(id)) continue
                    assets += asset
                } catch (error: Throwable) {
                    // A single unreadable or oversized screenshot must not
                    // hide the rest of the discovery batch.
                    skipped +=
                        mapOf(
                            "reference" to row.uri.toString(),
                            "displayName" to row.displayName,
                            "code" to
                                ((error as? HostBridgeException)?.code
                                    ?: AndroidMediaErrorCode.UNSUPPORTED_IMAGE_DATA),
                            "message" to
                                (error.message ?: "The screenshot could not be read."),
                        )
                }
            }
            mapOf(
                "assets" to assets,
                "skippedCount" to skipped.size,
                "skipped" to skipped,
            )
        }
    }

    private fun extractVideoFrames(call: MethodCall, result: MethodChannel.Result) {
        val args = arguments(call)
        val operationId = requiredString(args, "operationId")
        val reference = requiredString(args, "reference")
        val displayName = requiredString(args, "displayName")
        val requestedMaximum = (args["maximumFrames"] as? Number)?.toLong()
        val byteQuota =
            ((args["byteQuota"] as? Number)?.toLong()
                ?: VideoFrameExtractor.DEFAULT_BYTE_QUOTA)
        if (requestedMaximum == null || requestedMaximum !in 2L..Int.MAX_VALUE.toLong()) {
            result.error(
                AndroidMediaErrorCode.INVALID_ARGUMENTS,
                "maximumFrames must be at least two.",
                errorDetails(
                    "extractVideoFrames",
                    recoverable = true,
                    extra = mapOf("field" to "maximumFrames"),
                ),
            )
            return
        }
        if (byteQuota <= 0L) {
            result.error(
                AndroidMediaErrorCode.INVALID_ARGUMENTS,
                "byteQuota must be positive.",
                errorDetails(
                    "extractVideoFrames",
                    recoverable = true,
                    extra = mapOf("field" to "byteQuota"),
                ),
            )
            return
        }
        videoFrameExtractor.begin(operationId)
        try {
            runIo("extractVideoFrames", result) {
                videoFrameExtractor.extract(
                    operationId = operationId,
                    reference = reference,
                    requestedDisplayName = displayName,
                    requestedMaximumFrames = requestedMaximum.toInt(),
                    byteQuota = byteQuota,
                ) { extractedFrames, totalFrames, stagedBytes ->
                    mainHandler.post {
                        emitHostEvent(
                            "videoImportProgress",
                            mapOf(
                                "operationId" to operationId,
                                "extractedFrames" to extractedFrames,
                                "totalFrames" to totalFrames,
                                "stagedBytes" to stagedBytes,
                            ),
                        )
                    }
                }
            }
        } catch (error: Throwable) {
            videoFrameExtractor.finish(operationId)
            throw error
        }
    }

    private fun cancelVideoFrameExtraction(call: MethodCall, result: MethodChannel.Result) {
        val operationId = requiredString(arguments(call), "operationId")
        result.success(
            mapOf(
                "accepted" to videoFrameExtractor.requestCancellation(operationId),
            ),
        )
    }

    private fun startScreenCapture(call: MethodCall, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.LOLLIPOP) {
            result.error(
                AndroidMediaErrorCode.UNSUPPORTED_API,
                "Android MediaProjection requires API 21 or newer.",
                errorDetails("startScreenCapture", recoverable = false),
            )
            return
        }
        if (pendingScreenCaptureResult != null) {
            result.error(
                AndroidMediaErrorCode.PERMISSION_REQUEST_IN_PROGRESS,
                "A screen-capture permission request is already open.",
                errorDetails("startScreenCapture", recoverable = true),
            )
            return
        }
        if (!screenCapture.canStart()) {
            result.error(
                AndroidMediaErrorCode.LIVE_CAPTURE_IN_PROGRESS,
                "Another live capture is already active.",
                errorDetails("startScreenCapture", recoverable = true),
            )
            return
        }
        val args = arguments(call)
        val options =
            AndroidScreenCapture.Options(
                maxDurationMillis =
                    (args["maxDurationMs"] as? Number)?.toLong()
                        ?: 5L * 60L * 1_000L,
                framesPerSecond = (args["framesPerSecond"] as? Number)?.toInt() ?: 30,
                maxWidth = (args["maxWidth"] as? Number)?.toInt() ?: 1_920,
                maxHeight = (args["maxHeight"] as? Number)?.toInt() ?: 1_080,
                includeAudio = args["includeAudio"] as? Boolean ?: false,
            )
        screenCapture.validateStartOptions(options)
        pendingScreenCaptureResult = result
        pendingScreenCaptureOptions = options
        try {
            activity.startActivityForResult(
                AndroidScreenCapture.permissionIntent(activity),
                REQUEST_SCREEN_CAPTURE,
            )
        } catch (error: Throwable) {
            pendingScreenCaptureResult = null
            pendingScreenCaptureOptions = null
            deliverError("startScreenCapture", result, error)
        }
    }

    private fun stopScreenCapture(call: MethodCall, result: MethodChannel.Result) {
        val captureId = requiredString(arguments(call), "captureId")
        runIo("stopScreenCapture", result) { screenCapture.stop(captureId) }
    }

    private fun cancelScreenCapture(call: MethodCall, result: MethodChannel.Result) {
        val captureId = requiredString(arguments(call), "captureId")
        runIo("cancelScreenCapture", result) {
            screenCapture.cancel(captureId)
            null
        }
    }

    private fun saveExport(call: MethodCall, result: MethodChannel.Result) {
        val args = arguments(call)
        val sourcePath = requiredString(args, "sourcePath")
        val displayName = requiredString(args, "displayName")
        val mimeType = args["mimeType"] as? String
        val relativePath = args["relativePath"] as? String
        if (
            Build.VERSION.SDK_INT <= Build.VERSION_CODES.P &&
                legacyExportPermissionState() != "granted"
        ) {
            result.error(
                AndroidMediaErrorCode.PERMISSION_REQUIRED,
                "Legacy storage permission is required to save exports on this device.",
                errorDetails(
                    "saveExport",
                    recoverable = true,
                    extra = mapOf("legacyExportPermission" to legacyExportPermissionState()),
                ),
            )
            return
        }
        runIo("saveExport", result) {
            mediaStore.saveExport(sourcePath, displayName, mimeType, relativePath)
        }
    }

    private fun selectSlicedExportTree(result: MethodChannel.Result) {
        if (pendingSlicedExportTree != null) {
            result.error(
                AndroidMediaErrorCode.PERMISSION_REQUEST_IN_PROGRESS,
                "A sliced export folder picker is already open.",
                errorDetails("selectSlicedExportTree", recoverable = true),
            )
            return
        }
        pendingSlicedExportTree = result
        try {
            activity.startActivityForResult(
                Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                    addFlags(Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
                },
                REQUEST_SLICED_EXPORT_TREE,
            )
        } catch (error: Throwable) {
            pendingSlicedExportTree = null
            deliverError("selectSlicedExportTree", result, error)
        }
    }

    private fun publishSlicedExport(call: MethodCall, result: MethodChannel.Result) {
        val args = arguments(call)
        val sourceDirectory = requiredString(args, "sourceDirectory")
        val treeUri = requiredString(args, "treeUri")
        val collectionName = requiredString(args, "collectionName")
        runIo("publishSlicedExport", result) {
            safExporter.publish(sourceDirectory, treeUri, collectionName)
        }
    }

    private fun discardSlicedExport(call: MethodCall, result: MethodChannel.Result) {
        val sourceDirectory = requiredString(arguments(call), "sourceDirectory")
        runIo("discardSlicedExport", result) {
            if (!safExporter.discard(sourceDirectory)) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.CACHE_UNAVAILABLE,
                    message = "The sliced export staging directory could not be removed.",
                )
            }
            mapOf("discarded" to true)
        }
    }

    private fun shareFiles(call: MethodCall, result: MethodChannel.Result) {
        val args = arguments(call)
        val references = stringList(args, "references").take(MAX_SHARED_EXPORTS)
        if (references.isEmpty()) {
            result.error(
                AndroidMediaErrorCode.INVALID_ARGUMENTS,
                "At least one export reference is required.",
                errorDetails("shareFiles", recoverable = true),
            )
            return
        }
        val text = args["text"] as? String
        val subject = args["subject"] as? String
        ioExecutor.execute {
            try {
                val prepared = prepareOutboundShares(references)
                mainHandler.post {
                    try {
                        launchShareSheet(prepared, text, subject)
                        result.success(mapOf("launched" to true, "count" to prepared.uris.size))
                    } catch (error: Throwable) {
                        deliverError("shareFiles", result, error)
                    }
                }
            } catch (error: Throwable) {
                mainHandler.post { deliverError("shareFiles", result, error) }
            }
        }
    }

    private fun requestDeleteOriginals(call: MethodCall, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            result.error(
                AndroidMediaErrorCode.UNSUPPORTED_API,
                "System-mediated batch deletion requires Android 11 or newer.",
                errorDetails("requestDeleteOriginals", recoverable = false),
            )
            return
        }
        if (pendingDeletion != null) {
            result.error(
                AndroidMediaErrorCode.DELETION_REQUEST_IN_PROGRESS,
                "A MediaStore deletion request is already open.",
                errorDetails("requestDeleteOriginals", recoverable = true),
            )
            return
        }
        val args = arguments(call)
        val references = stringList(args, "originalReferences").distinct()
        if (references.isEmpty()) {
            result.error(
                AndroidMediaErrorCode.INVALID_ARGUMENTS,
                "At least one original MediaStore reference is required.",
                errorDetails("requestDeleteOriginals", recoverable = true),
            )
            return
        }
        val uris =
            references.map { reference ->
                val uri = Uri.parse(reference)
                if (
                    uri.scheme != ContentResolver.SCHEME_CONTENT ||
                        uri.authority != MediaStore.AUTHORITY ||
                        uri.lastPathSegment?.toLongOrNull() == null
                ) {
                    throw HostBridgeException(
                        code = AndroidMediaErrorCode.INVALID_MEDIA_REFERENCE,
                        message = "Only Android MediaStore references can be deleted.",
                    )
                }
                uri
            }
        val permanent = args["permanent"] as? Boolean ?: false
        if (references.size > MAX_DELETE_ORIGINALS) {
            result.error(
                AndroidMediaErrorCode.INVALID_ARGUMENTS,
                "At most $MAX_DELETE_ORIGINALS original assets can be deleted at once.",
                errorDetails("requestDeleteOriginals", recoverable = true),
            )
            return
        }
        val action = if (permanent) "delete" else "trash"
        try {
            val consent =
                if (permanent) {
                    MediaStore.createDeleteRequest(activity.contentResolver, uris)
                } else {
                    MediaStore.createTrashRequest(activity.contentResolver, uris, true)
                }
            pendingDeletion = PendingDeletion(result, uris.size, action)
            activity.startIntentSenderForResult(
                consent.intentSender,
                REQUEST_DELETE_MEDIA,
                null,
                0,
                0,
                0,
            )
        } catch (error: Throwable) {
            pendingDeletion = null
            deliverError("requestDeleteOriginals", result, error)
        }
    }

    private fun releaseTemporaryAssets(call: MethodCall, result: MethodChannel.Result) {
        val paths = stringList(arguments(call), "localPaths")
        runIo("releaseTemporaryAssets", result) {
            val temporaryRoots =
                listOf(
                    File(activity.cacheDir, "normalized"),
                    File(activity.cacheDir, "live-captures"),
                    File(activity.cacheDir, "stitcher_exports"),
                    File(activity.cacheDir, "file_picker"),
                ).mapNotNull { runCatching { it.canonicalFile }.getOrNull() }
            val pendingPaths = synchronized(pendingSharedAssets) {
                pendingSharedAssets.mapNotNull { it["localPath"] as? String }.toSet()
            }
            var deleted = 0
            var preserved = 0
            for (path in paths) {
                if (path in pendingPaths) {
                    preserved += 1
                    continue
                }
                if (temporaryRoots.any { root -> ManagedCacheFiles.deleteFile(root, path) }) {
                    deleted += 1
                }
            }
            mapOf("deletedCount" to deleted, "preservedPendingCount" to preserved)
        }
    }

    private fun loadPendingSharedAssets(): MutableList<Map<String, Any?>> {
        val encoded = preferences.getString(PREFERENCE_PENDING_SHARED_ASSETS, null)
            ?: return mutableListOf()
        val cacheRoot = runCatching {
            File(activity.cacheDir, "normalized/shared-intake").canonicalFile
        }.getOrNull() ?: return mutableListOf()
        return runCatching {
            val array = JSONArray(encoded)
            buildList<Map<String, Any?>> {
                for (index in 0 until array.length()) {
                    val item = array.optJSONObject(index) ?: continue
                    val localPath = item.optString("localPath", "")
                    val candidate = runCatching { File(localPath).canonicalFile }.getOrNull()
                        ?: continue
                    if (
                        !candidate.isFile ||
                            !candidate.path.startsWith(cacheRoot.path + File.separator)
                    ) {
                        continue
                    }
                    val asset = linkedMapOf<String, Any?>()
                    val keys = item.keys()
                    while (keys.hasNext()) {
                        val key = keys.next()
                        val value = item.get(key)
                        asset[key] = if (value === JSONObject.NULL) null else value
                    }
                    add(asset)
                }
            }.toMutableList()
        }.getOrElse { mutableListOf() }
    }

    /** Must be called while holding the pendingSharedAssets monitor. */
    private fun persistPendingSharedAssetsLocked(
        assets: List<Map<String, Any?>> = pendingSharedAssets,
    ) {
        val array = JSONArray()
        for (asset in assets) {
            val item = JSONObject()
            for ((key, value) in asset) {
                item.put(key, value ?: JSONObject.NULL)
            }
            array.put(item)
        }
        if (
            !preferences.edit()
                .putString(PREFERENCE_PENDING_SHARED_ASSETS, array.toString())
                .commit()
        ) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.CACHE_UNAVAILABLE,
                message = "The pending shared-image queue could not be saved.",
            )
        }
    }

    private fun deleteNormalizedAsset(path: String?, cacheRoot: File? = null): Boolean {
        val root = cacheRoot ?: File(activity.cacheDir, "normalized").canonicalFile
        return ManagedCacheFiles.deleteFile(root, path)
    }

    private fun registerMediaObserver() {
        if (observerRegistered) return
        val collection =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
            } else {
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            }
        runCatching {
            activity.contentResolver.registerContentObserver(collection, true, mediaObserver)
            observerRegistered = true
        }
    }

    private fun unregisterMediaObserver() {
        if (!observerRegistered) return
        runCatching { activity.contentResolver.unregisterContentObserver(mediaObserver) }
        observerRegistered = false
    }

    private fun scheduleMediaStoreChanged() {
        if (!isForeground) return
        mainHandler.removeCallbacks(mediaChangeNotification)
        mainHandler.postDelayed(mediaChangeNotification, MEDIA_OBSERVER_DEBOUNCE_MILLIS)
    }

    private fun extractSharedUris(intent: Intent): List<Uri> {
        val uris = linkedSetOf<Uri>()
        intent.clipData?.let { clip ->
            for (index in 0 until clip.itemCount) {
                clip.getItemAt(index).uri?.let(uris::add)
            }
        }
        when (intent.action) {
            Intent.ACTION_SEND -> getSingleStream(intent)?.let(uris::add)
            Intent.ACTION_SEND_MULTIPLE -> uris.addAll(getMultipleStreams(intent))
        }
        return uris.toList()
    }

    private fun getSingleStream(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            (intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri)
        }

    private fun getMultipleStreams(intent: Intent): List<Uri> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
        } else {
            @Suppress("DEPRECATION")
            (intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty())
        }

    private fun prepareOutboundShares(references: List<String>): PreparedShares {
        val directory = File(activity.cacheDir, "shared-outbound")
        if (!directory.mkdirs() && !directory.isDirectory) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.SHARE_CACHE_UNAVAILABLE,
                message = "The Android sharing cache could not be created.",
            )
        }
        val expiration = System.currentTimeMillis() - OUTBOUND_CACHE_TTL_MILLIS
        directory.listFiles()?.filter { it.lastModified() < expiration }?.forEach(File::delete)

        val uris = arrayListOf<Uri>()
        val mimeTypes = mutableListOf<String>()
        for ((index, reference) in references.withIndex()) {
            if (reference.startsWith("content://")) {
                val uri = Uri.parse(reference)
                uris += uri
                mimeTypes +=
                    ScreenshotClassifier.canonicalExportMimeType(
                        activity.contentResolver.getType(uri),
                    ) ?: "application/octet-stream"
                continue
            }
            val source = File(reference)
            if (!source.isFile) {
                throw HostBridgeException(
                    code = AndroidMediaErrorCode.SHARE_SOURCE_MISSING,
                    message = "An exported file could not be found.",
                    details = mapOf("index" to index),
                )
            }
            val safeName = ScreenshotClassifier.safeFileName(source.name, "export-$index")
            val destination = File(directory, "${System.nanoTime()}-$safeName")
            source.copyTo(destination, overwrite = false)
            val uri =
                FileProvider.getUriForFile(
                    activity,
                    "${activity.packageName}.fileprovider",
                    destination,
                )
            uris += uri
            mimeTypes += mimeTypeForName(safeName)
        }
        return PreparedShares(uris, mimeTypes)
    }

    private fun launchShareSheet(prepared: PreparedShares, text: String?, subject: String?) {
        val type =
            when {
                prepared.mimeTypes.all { it == prepared.mimeTypes.first() } -> prepared.mimeTypes.first()
                prepared.mimeTypes.all { it.startsWith("image/") } -> "image/*"
                else -> "*/*"
            }
        val sendIntent =
            Intent(if (prepared.uris.size == 1) Intent.ACTION_SEND else Intent.ACTION_SEND_MULTIPLE).apply {
                this.type = type
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                clipData = ClipData.newUri(activity.contentResolver, "Stitcher export", prepared.uris.first())
                for (uri in prepared.uris.drop(1)) clipData?.addItem(ClipData.Item(uri))
                if (prepared.uris.size == 1) {
                    putExtra(Intent.EXTRA_STREAM, prepared.uris.first())
                } else {
                    putParcelableArrayListExtra(Intent.EXTRA_STREAM, prepared.uris)
                }
                text?.let { putExtra(Intent.EXTRA_TEXT, it) }
                subject?.let { putExtra(Intent.EXTRA_SUBJECT, it) }
            }
        activity.startActivity(Intent.createChooser(sendIntent, "Share stitched export"))
    }

    private fun mimeTypeForName(name: String): String =
        when (ScreenshotClassifier.extensionFor(name, null).lowercase(Locale.ROOT)) {
            "png" -> "image/png"
            "jpg", "jpeg" -> "image/jpeg"
            "webp" -> "image/webp"
            "avif" -> "image/avif"
            "heic", "heif" -> "image/heic"
            "pdf" -> "application/pdf"
            else -> "application/octet-stream"
        }

    private fun runIo(
        operation: String,
        result: MethodChannel.Result,
        block: () -> Any?,
    ) {
        ioExecutor.execute {
            try {
                val value = block()
                mainHandler.post { result.success(value) }
            } catch (error: Throwable) {
                mainHandler.post { deliverError(operation, result, error) }
            }
        }
    }

    private fun deliverError(
        operation: String,
        result: MethodChannel.Result,
        error: Throwable,
    ) {
        val bridgeError = error as? HostBridgeException
        val code =
            bridgeError?.code
                ?: if (error is SecurityException) {
                    AndroidMediaErrorCode.PERMISSION_DENIED
                } else {
                    AndroidMediaErrorCode.ANDROID_MEDIA_OPERATION_FAILED
                }
        val message = bridgeError?.message ?: "The Android host could not complete $operation."
        result.error(
            code,
            message,
            errorDetails(
                operation,
                recoverable = bridgeError?.code != AndroidMediaErrorCode.UNSUPPORTED_API,
                extra = bridgeError?.details.orEmpty() + ("causeType" to error.javaClass.simpleName),
            ),
        )
    }

    private fun errorDetails(
        operation: String,
        recoverable: Boolean,
        extra: Map<String, Any?> = emptyMap(),
    ): Map<String, Any?> =
        linkedMapOf<String, Any?>(
            "operation" to operation,
            "recoverable" to recoverable,
            "sdkInt" to Build.VERSION.SDK_INT,
            "contractVersion" to CONTRACT_VERSION,
        ).apply { putAll(extra) }

    private fun emitHostEvent(name: String, payload: Map<String, Any?>) {
        val currentChannel = channel ?: return
        runCatching {
            currentChannel.invokeMethod(
                "hostEvent",
                mapOf(
                    "type" to name,
                    "payload" to payload,
                    "contractVersion" to CONTRACT_VERSION,
                ),
            )
        }
    }

    private fun arguments(call: MethodCall): Map<*, *> = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()

    private fun requiredString(args: Map<*, *>, key: String): String {
        val value = args[key] as? String
        if (value.isNullOrBlank()) {
            throw HostBridgeException(
                code = AndroidMediaErrorCode.INVALID_ARGUMENTS,
                message = "$key is required.",
                details = mapOf("field" to key),
            )
        }
        return value
    }

    private fun stringList(args: Map<*, *>, key: String): List<String> =
        (args[key] as? List<*>)?.mapNotNull { it as? String }?.filter(String::isNotBlank).orEmpty()

    private data class PendingDeletion(
        val result: MethodChannel.Result,
        val count: Int,
        val action: String,
    )

    private data class PreparedShares(
        val uris: ArrayList<Uri>,
        val mimeTypes: List<String>,
    )

    companion object {
        const val CHANNEL_NAME = "com.crossplatformstitch/media"
        const val CONTRACT_VERSION = 2
        private const val REQUEST_MEDIA_PERMISSION = 7_421
        private const val REQUEST_LEGACY_EXPORT_PERMISSION = 7_424
        private const val REQUEST_DELETE_MEDIA = 7_422
        private const val REQUEST_SLICED_EXPORT_TREE = 7_423
        private const val REQUEST_SCREEN_CAPTURE = 7_425
        private const val EXTRA_ALREADY_HANDLED = "com.crossplatformstitch.extra.SHARE_HANDLED"
        private const val INTEGRATION_TEST_TOKEN = "stitcher-android-e2e-v1"
        private const val PREFERENCE_LEGACY_EXPORT_REQUESTED =
            "legacy_export_permission_requested"
        private const val PREFERENCE_PERMISSION_REQUESTED = "photo_permission_requested"
        private const val PREFERENCE_PENDING_SHARED_ASSETS = "pending_shared_assets_v1"
        private const val MAX_SHARED_IMAGES = 128
        private const val MAX_SHARED_EXPORTS = 32
        private const val MAX_DELETE_ORIGINALS = 2_000
        private const val MEDIA_OBSERVER_DEBOUNCE_MILLIS = 500L
        private const val DEFAULT_RECENT_WINDOW_MILLIS = 30L * 24L * 60L * 60L * 1000L
        private const val OUTBOUND_CACHE_TTL_MILLIS = 24L * 60L * 60L * 1000L
        private const val NORMALIZED_CACHE_TTL_MILLIS = 24L * 60L * 60L * 1000L
        private const val SLICED_EXPORT_CACHE_TTL_MILLIS = 24L * 60L * 60L * 1000L
    }
}
