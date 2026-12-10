package com.stitcher.stitcher

import android.app.Activity
import java.io.File
import java.nio.file.Files
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class AndroidScreenCaptureTest {
    @Test
    fun coordinatorEntersForegroundStrictlyBeforeAcquiringProjection() {
        val events = Collections.synchronizedList(mutableListOf<String>())
        val coordinator =
            MediaProjectionForegroundCoordinator<String>(
                timeoutMillis = 1_000L,
                isMainThread = { false },
            )
        val executor = Executors.newSingleThreadExecutor()
        try {
            val lease =
                coordinator.acquire(
                    requestId = "req-1",
                    cancellation = AtomicBoolean(false),
                    startService = { id ->
                        events += "service:start:$id"
                        executor.execute {
                            coordinator.onServiceStarted(
                                requestId = id,
                                enterForeground = { events += "service:enterForeground:$id" },
                                stopService = { events += "service:stop:$id" },
                                releaseOrphanProjection = { events += "projection:orphan:$it" },
                            )
                        }
                    },
                    acquireProjection = {
                        events += "projection:get"
                        "fake-projection"
                    },
                    releaseOrphanProjection = { events += "projection:orphan:$it" },
                    onServiceUnexpectedStop = { events += "service:unexpectedStop" },
                )

            assertEquals("fake-projection", lease.projection)
            assertTrue(lease.isActive())
            assertEquals(
                listOf(
                    "service:start:req-1",
                    "service:enterForeground:req-1",
                    "projection:get",
                ),
                events,
            )

            // Stopping the lease must be idempotent.
            lease.stopService()
            lease.stopService()
            assertFalse(lease.isActive())
            assertEquals(
                listOf(
                    "service:start:req-1",
                    "service:enterForeground:req-1",
                    "projection:get",
                    "service:stop:req-1",
                ),
                events,
            )
        } finally {
            executor.shutdownNow()
        }
    }

    @Test
    fun coordinatorFailsFastIfEnterForegroundThrowsWithoutCallingGetMediaProjection() {
        val events = Collections.synchronizedList(mutableListOf<String>())
        val coordinator =
            MediaProjectionForegroundCoordinator<String>(
                timeoutMillis = 5_000L,
                isMainThread = { false },
            )
        val executor = Executors.newSingleThreadExecutor()
        try {
            val error =
                assertHostError(AndroidMediaErrorCode.PERMISSION_DENIED) {
                    coordinator.acquire(
                        requestId = "req-fail-fg",
                        cancellation = AtomicBoolean(false),
                        startService = { id ->
                            executor.execute {
                                coordinator.onServiceStarted(
                                    requestId = id,
                                    enterForeground = {
                                        events += "enterForeground:throw"
                                        throw SecurityException("missing FGS permission")
                                    },
                                    stopService = { events += "service:stop" },
                                    releaseOrphanProjection = { events += "orphan:$it" },
                                )
                            }
                        },
                        acquireProjection = {
                            events += "projection:shouldNotRun"
                            "unexpected"
                        },
                        releaseOrphanProjection = {},
                        onServiceUnexpectedStop = {},
                    )
                }

            assertEquals(AndroidMediaErrorCode.PERMISSION_DENIED, error.code)
            assertEquals(listOf("enterForeground:throw", "service:stop"), events)
        } finally {
            executor.shutdownNow()
        }
    }

    @Test
    fun coordinatorHandlesTimeoutAndStillCallsEnterForegroundThenStopOnLateServiceStart() {
        val events = Collections.synchronizedList(mutableListOf<String>())
        val coordinator =
            MediaProjectionForegroundCoordinator<String>(
                timeoutMillis = 40L,
                isMainThread = { false },
            )

        val error =
            assertHostError(AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED) {
                coordinator.acquire(
                    requestId = "req-timeout",
                    cancellation = AtomicBoolean(false),
                    startService = { events += "service:start:$it" },
                    acquireProjection = {
                        events += "projection:shouldNotRun"
                        "unexpected"
                    },
                    releaseOrphanProjection = {},
                    onServiceUnexpectedStop = {},
                )
            }
        assertEquals(AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED, error.code)

        // Late onStartCommand must still enter foreground first (avoiding OS FGS crash)
        // and then stop itself without calling getMediaProjection.
        coordinator.onServiceStarted(
            requestId = "req-timeout",
            enterForeground = { events += "service:enterForeground:late" },
            stopService = { events += "service:stop:late" },
            releaseOrphanProjection = { events += "projection:orphan:$it" },
        )

        assertEquals(
            listOf(
                "service:start:req-timeout",
                "service:enterForeground:late",
                "service:stop:late",
            ),
            events,
        )
    }

    @Test
    fun coordinatorCancelsPendingStartAndScopeProtectsNewerLeaseStop() {
        val events = Collections.synchronizedList(mutableListOf<String>())
        val coordinator =
            MediaProjectionForegroundCoordinator<String>(
                timeoutMillis = 5_000L,
                isMainThread = { false },
            )
        val executor = Executors.newSingleThreadExecutor()
        try {
            val started = CountDownLatch(1)
            val cancellation = AtomicBoolean(false)
            val future =
                executor.submit<Throwable?> {
                    try {
                        coordinator.acquire(
                            requestId = "req-cancel",
                            cancellation = cancellation,
                            startService = { started.countDown() },
                            acquireProjection = { "unexpected" },
                            releaseOrphanProjection = { events += "orphan:$it" },
                            onServiceUnexpectedStop = {},
                        )
                        null
                    } catch (error: Throwable) {
                        error
                    }
                }

            assertTrue(started.await(2, TimeUnit.SECONDS))
            cancellation.set(true)
            coordinator.cancelPending("req-cancel")
            val thrown = future.get(2, TimeUnit.SECONDS) as? HostBridgeException
            assertNotNull(thrown)
            assertEquals(AndroidMediaErrorCode.HOST_DETACHED, thrown!!.code)

            // Subsequent session acquires a fresh lease; stale stops from req-cancel cannot stop it.
            val lease2 =
                coordinator.acquire(
                    requestId = "req-2",
                    cancellation = AtomicBoolean(false),
                    startService = { id ->
                        coordinator.onServiceStarted(
                            requestId = id,
                            enterForeground = { events += "enter:$id" },
                            stopService = { events += "stop:$id" },
                            releaseOrphanProjection = {},
                        )
                    },
                    acquireProjection = { "proj-2" },
                    releaseOrphanProjection = {},
                    onServiceUnexpectedStop = { events += "unexpected:req-2" },
                )
            coordinator.stopLease("req-cancel")
            assertTrue(lease2.isActive())
            coordinator.onServiceDestroyed("req-2")
            assertFalse(lease2.isActive())
            assertTrue(events.contains("unexpected:req-2"))
        } finally {
            executor.shutdownNow()
        }
    }

    @Test
    fun coordinatorRejectsBlockingAcquisitionOnMainThread() {
        val coordinator =
            MediaProjectionForegroundCoordinator<String>(
                timeoutMillis = 1_000L,
                isMainThread = { true },
            )
        var serviceStarted = false
        assertHostError(AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED) {
            coordinator.acquire(
                requestId = "req-main",
                cancellation = AtomicBoolean(false),
                startService = { serviceStarted = true },
                acquireProjection = { "unexpected" },
                releaseOrphanProjection = {},
                onServiceUnexpectedStop = {},
            )
        }
        assertFalse(serviceStarted)
    }

    @Test
    fun coordinatorReleasesOrphanProjectionWhenCancelledMidAcquisition() {
        val events = Collections.synchronizedList(mutableListOf<String>())
        val coordinator =
            MediaProjectionForegroundCoordinator<String>(
                timeoutMillis = 5_000L,
                isMainThread = { false },
            )
        val executor = Executors.newFixedThreadPool(2)
        try {
            val enteredProjectionGet = CountDownLatch(1)
            val allowProjectionReturn = CountDownLatch(1)
            val serviceDone = CountDownLatch(1)
            val cancellation = AtomicBoolean(false)

            val acquireFuture =
                executor.submit<Throwable?> {
                    try {
                        coordinator.acquire(
                            requestId = "req-race",
                            cancellation = cancellation,
                            startService = { id ->
                                executor.execute {
                                    coordinator.onServiceStarted(
                                        requestId = id,
                                        enterForeground = { events += "enter" },
                                        stopService = { events += "stopService" },
                                        releaseOrphanProjection = { events += "orphan:$it" },
                                    )
                                    serviceDone.countDown()
                                }
                            },
                            acquireProjection = {
                                enteredProjectionGet.countDown()
                                allowProjectionReturn.await(2, TimeUnit.SECONDS)
                                "orphan-proj"
                            },
                            releaseOrphanProjection = { events += "orphan:$it" },
                            onServiceUnexpectedStop = {},
                        )
                        null
                    } catch (error: Throwable) {
                        error
                    }
                }

            assertTrue(enteredProjectionGet.await(2, TimeUnit.SECONDS))
            cancellation.set(true)
            coordinator.cancelPending("req-race")
            val thrown = acquireFuture.get(2, TimeUnit.SECONDS) as? HostBridgeException
            assertNotNull(thrown)
            assertEquals(AndroidMediaErrorCode.HOST_DETACHED, thrown!!.code)

            allowProjectionReturn.countDown()
            assertTrue(serviceDone.await(2, TimeUnit.SECONDS))
            assertTrue(events.contains("enter"))
            assertTrue(events.contains("orphan:orphan-proj"))
            assertTrue(events.contains("stopService"))
        } finally {
            executor.shutdownNow()
        }
    }

    @Test
    fun validatesLiveCaptureOptionsAndAudioSupportBeforeStartingForegroundService() {
        val sandbox = Files.createTempDirectory("stitcher-capture-validate").toFile()
        try {
            val env = FakeCaptureEnvironment(sandbox)
            val capture = AndroidScreenCapture(env)
            val valid = defaultOptions()

            assertHostError(AndroidMediaErrorCode.INVALID_ARGUMENTS) {
                capture.startWithConsent(
                    Activity.RESULT_OK,
                    "consent",
                    valid.copy(maxDurationMillis = 999L),
                )
            }
            assertHostError(AndroidMediaErrorCode.INVALID_ARGUMENTS) {
                capture.startWithConsent(
                    Activity.RESULT_OK,
                    "consent",
                    valid.copy(maxDurationMillis = 300_001L),
                )
            }
            assertHostError(AndroidMediaErrorCode.INVALID_ARGUMENTS) {
                capture.startWithConsent(
                    Activity.RESULT_OK,
                    "consent",
                    valid.copy(framesPerSecond = 0),
                )
            }
            assertHostError(AndroidMediaErrorCode.INVALID_ARGUMENTS) {
                capture.startWithConsent(
                    Activity.RESULT_OK,
                    "consent",
                    valid.copy(framesPerSecond = 61),
                )
            }
            assertHostError(AndroidMediaErrorCode.INVALID_ARGUMENTS) {
                capture.startWithConsent(
                    Activity.RESULT_OK,
                    "consent",
                    valid.copy(maxWidth = 159),
                )
            }
            assertHostError(AndroidMediaErrorCode.INVALID_ARGUMENTS) {
                capture.startWithConsent(
                    Activity.RESULT_OK,
                    "consent",
                    valid.copy(maxHeight = 2_561),
                )
            }
            assertHostError(AndroidMediaErrorCode.LIVE_CAPTURE_AUDIO_UNSUPPORTED) {
                capture.startWithConsent(
                    Activity.RESULT_OK,
                    "consent",
                    valid.copy(includeAudio = true),
                )
            }
            assertHostError(AndroidMediaErrorCode.PERMISSION_DENIED) {
                capture.startWithConsent(Activity.RESULT_CANCELED, "consent", valid)
            }
            assertHostError(AndroidMediaErrorCode.PERMISSION_DENIED) {
                capture.startWithConsent(Activity.RESULT_OK, null, valid)
            }

            assertTrue(env.events.isEmpty())
            assertTrue(capture.canStart())
        } finally {
            sandbox.deleteRecursively()
        }
    }

    @Test
    fun startAndStopFollowForegroundOrderingAndCleanUpService() {
        val sandbox = Files.createTempDirectory("stitcher-capture-stop").toFile()
        try {
            val env = FakeCaptureEnvironment(sandbox)
            val capture = AndroidScreenCapture(env)

            val started =
                capture.startWithConsent(
                    Activity.RESULT_OK,
                    "consent",
                    defaultOptions().copy(maxWidth = 720, maxHeight = 1_280),
                )
            val captureId = started["captureId"] as String
            assertFalse(capture.canStart())

            // Second concurrent session is rejected without starting another foreground service.
            assertHostError(AndroidMediaErrorCode.LIVE_CAPTURE_IN_PROGRESS) {
                capture.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())
            }

            val result = capture.stop(captureId)
            assertTrue(capture.canStart())

            val outputFile = File(result["localPath"] as String)
            assertTrue(outputFile.isFile)
            assertTrue(outputFile.length() > 0L)
            assertEquals("$captureId.mp4", result["displayName"])
            assertEquals("video/mp4", result["mimeType"])
            assertEquals(576, env.configuredWidth)
            assertEquals(1_280, env.configuredHeight)

            assertEquals(
                listOf(
                    "foreground:start",
                    "foreground:entered",
                    "projection:acquire",
                    "recorder:configure",
                    "recorder:prepare",
                    "projection:registerCallback",
                    "projection:createVirtualDisplay",
                    "recorder:start",
                    "timer:schedule",
                    "timer:cancel",
                    "recorder:stop",
                    "recorder:reset",
                    "recorder:release",
                    "display:release",
                    "projection:unregisterCallback",
                    "projection:stop",
                    "foreground:stop",
                ),
                env.events,
            )

            // Duplicate stop or invalid captureId returns typed errors.
            assertHostError(AndroidMediaErrorCode.LIVE_CAPTURE_NOT_FOUND) {
                capture.stop(captureId)
            }
            assertHostError(AndroidMediaErrorCode.INVALID_ARGUMENTS) {
                capture.stop("   ")
            }
        } finally {
            sandbox.deleteRecursively()
        }
    }

    @Test
    fun stopWithEmptyOutputDeletesStubThrowsAndResetsCanStart() {
        val sandbox = Files.createTempDirectory("stitcher-capture-empty").toFile()
        try {
            val env = FakeCaptureEnvironment(sandbox, writeNonEmptyOutput = false)
            val capture = AndroidScreenCapture(env)
            val captureId =
                capture.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())["captureId"]
                    as String

            assertHostError(AndroidMediaErrorCode.LIVE_CAPTURE_FAILED) {
                capture.stop(captureId)
            }

            assertTrue(capture.canStart())
            assertTrue(env.events.contains("foreground:stop"))
            assertEquals(0, env.cacheDirectory().listFiles()?.size ?: 0)
        } finally {
            sandbox.deleteRecursively()
        }
    }

    @Test
    fun cancelStopsForegroundServiceReleasesResourcesAndDeletesRecording() {
        val sandbox = Files.createTempDirectory("stitcher-capture-cancel").toFile()
        try {
            val env = FakeCaptureEnvironment(sandbox)
            val capture = AndroidScreenCapture(env)
            val captureId =
                capture.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())["captureId"]
                    as String
            val staged = File(env.cacheDirectory(), "$captureId.mp4")
            assertTrue(staged.isFile)

            capture.cancel(captureId)

            assertTrue(capture.canStart())
            assertFalse(staged.exists())
            assertTrue(env.events.contains("recorder:stop"))
            assertTrue(env.events.contains("recorder:release"))
            assertTrue(env.events.contains("display:release"))
            assertTrue(env.events.contains("projection:stop"))
            assertTrue(env.events.contains("foreground:stop"))
            assertHostError(AndroidMediaErrorCode.LIVE_CAPTURE_NOT_FOUND) {
                capture.cancel(captureId)
            }
        } finally {
            sandbox.deleteRecursively()
        }
    }

    @Test
    fun startFailureCleansUpRecorderDisplayProjectionFileAndForegroundService() {
        val sandbox = Files.createTempDirectory("stitcher-capture-start-fail").toFile()
        try {
            // Case 1: createVirtualDisplay returns null after recorder.prepare()
            val nullDisplayEnv = FakeCaptureEnvironment(sandbox, failNullDisplay = true)
            val capture1 = AndroidScreenCapture(nullDisplayEnv)
            assertHostError(AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED) {
                capture1.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())
            }
            assertTrue(capture1.canStart())
            assertTrue(nullDisplayEnv.events.contains("recorder:reset"))
            assertTrue(nullDisplayEnv.events.contains("recorder:release"))
            assertTrue(nullDisplayEnv.events.contains("projection:unregisterCallback"))
            assertTrue(nullDisplayEnv.events.contains("projection:stop"))
            assertTrue(nullDisplayEnv.events.contains("foreground:stop"))
            assertEquals(0, nullDisplayEnv.cacheDirectory().listFiles()?.size ?: 0)

            // Case 2: MediaRecorder.start() throws after display creation
            val startFailEnv = FakeCaptureEnvironment(sandbox, failRecorderStart = true)
            val capture2 = AndroidScreenCapture(startFailEnv)
            assertHostError(AndroidMediaErrorCode.LIVE_CAPTURE_START_FAILED) {
                capture2.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())
            }
            assertTrue(capture2.canStart())
            assertTrue(startFailEnv.events.contains("recorder:release"))
            assertTrue(startFailEnv.events.contains("display:release"))
            assertTrue(startFailEnv.events.contains("projection:stop"))
            assertTrue(startFailEnv.events.contains("foreground:stop"))
            assertEquals(0, startFailEnv.cacheDirectory().listFiles()?.size ?: 0)
        } finally {
            sandbox.deleteRecursively()
        }
    }

    @Test
    fun projectionCallbackStopAndMaxDurationAndServiceDestroyCleanUpForegroundService() {
        val sandbox = Files.createTempDirectory("stitcher-capture-callbacks").toFile()
        try {
            // 1) System MediaProjection.Callback.onStop()
            val env1 = FakeCaptureEnvironment(sandbox)
            val capture1 = AndroidScreenCapture(env1)
            val id1 =
                capture1.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())["captureId"]
                    as String
            env1.triggerProjectionStop()
            assertTrue(env1.events.contains("foreground:stop"))
            val stopped = capture1.stop(id1)
            assertTrue(File(stopped["localPath"] as String).isFile)
            assertTrue(capture1.canStart())

            // 2) Cancel after Callback.onStop() still deletes the partial file
            val env2 = FakeCaptureEnvironment(sandbox)
            val capture2 = AndroidScreenCapture(env2)
            val id2 =
                capture2.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())["captureId"]
                    as String
            val file2 = File(env2.cacheDirectory(), "$id2.mp4")
            env2.triggerProjectionStop()
            assertTrue(file2.exists())
            capture2.cancel(id2)
            assertFalse(file2.exists())
            assertTrue(capture2.canStart())

            // 3) Max-duration timer expiration stops recorder & foreground service
            val env3 = FakeCaptureEnvironment(sandbox)
            val capture3 = AndroidScreenCapture(env3)
            val id3 =
                capture3.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())["captureId"]
                    as String
            env3.triggerTimer()
            assertTrue(env3.events.contains("recorder:stop"))
            assertTrue(env3.events.contains("foreground:stop"))
            assertTrue(File(capture3.stop(id3)["localPath"] as String).isFile)

            // 4) Unexpected foreground service destroy stops capture cleanly
            val env4 = FakeCaptureEnvironment(sandbox)
            val capture4 = AndroidScreenCapture(env4)
            val id4 =
                capture4.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())["captureId"]
                    as String
            env4.triggerServiceUnexpectedStop()
            assertTrue(env4.events.contains("recorder:stop"))
            assertTrue(env4.events.contains("projection:stop"))
            assertTrue(File(capture4.stop(id4)["localPath"] as String).isFile)
        } finally {
            sandbox.deleteRecursively()
        }
    }

    @Test
    fun disposeStopsActiveAndInFlightStartsAndBlocksSubsequentCaptures() {
        val sandbox = Files.createTempDirectory("stitcher-capture-dispose").toFile()
        val executor = Executors.newSingleThreadExecutor()
        try {
            // Active session dispose
            val env1 = FakeCaptureEnvironment(sandbox)
            val capture1 = AndroidScreenCapture(env1)
            val id1 =
                capture1.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())["captureId"]
                    as String
            val file1 = File(env1.cacheDirectory(), "$id1.mp4")
            capture1.dispose()
            assertFalse(capture1.canStart())
            assertFalse(file1.exists())
            assertTrue(env1.events.contains("foreground:stop"))
            assertHostError(AndroidMediaErrorCode.HOST_DETACHED) {
                capture1.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())
            }

            // In-flight acquisition cancelled by dispose()
            val acquireStarted = CountDownLatch(1)
            val releaseAcquire = CountDownLatch(1)
            val env2 =
                FakeCaptureEnvironment(
                    sandbox,
                    onAcquireHook = {
                        acquireStarted.countDown()
                        releaseAcquire.await(2, TimeUnit.SECONDS)
                    },
                )
            val capture2 = AndroidScreenCapture(env2)
            val outcome = AtomicReference<Throwable?>()
            val done = CountDownLatch(1)
            executor.execute {
                try {
                    capture2.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())
                } catch (error: Throwable) {
                    outcome.set(error)
                } finally {
                    done.countDown()
                }
            }
            assertTrue(acquireStarted.await(2, TimeUnit.SECONDS))
            capture2.dispose()
            releaseAcquire.countDown()
            assertTrue(done.await(2, TimeUnit.SECONDS))
            val error = outcome.get() as? HostBridgeException
            assertNotNull(error)
            assertEquals(AndroidMediaErrorCode.HOST_DETACHED, error!!.code)
            assertTrue(env2.events.contains("projection:stop"))
            assertTrue(env2.events.contains("foreground:stop"))
        } finally {
            executor.shutdownNow()
            sandbox.deleteRecursively()
        }
    }

    @Test
    fun computeCaptureDimensionsPreservesAspectRatioAndEvenDimensions() {
        assertEquals(
            576 to 1_280,
            AndroidScreenCapture.computeCaptureDimensions(
                sourceWidth = 1_080,
                sourceHeight = 2_400,
                maxWidth = 720,
                maxHeight = 1_280,
            ),
        )
        assertEquals(
            1_280 to 720,
            AndroidScreenCapture.computeCaptureDimensions(
                sourceWidth = 1_920,
                sourceHeight = 1_080,
                maxWidth = 1_280,
                maxHeight = 720,
            ),
        )
        // Does not upscale smaller displays.
        assertEquals(
            640 to 480,
            AndroidScreenCapture.computeCaptureDimensions(
                sourceWidth = 640,
                sourceHeight = 480,
                maxWidth = 1_920,
                maxHeight = 1_080,
            ),
        )
        // Odd inputs clamp to even dimensions within bounds.
        val (oddW, oddH) =
            AndroidScreenCapture.computeCaptureDimensions(
                sourceWidth = 1_081,
                sourceHeight = 2_401,
                maxWidth = 721,
                maxHeight = 1_281,
            )
        assertEquals(0, oddW % 2)
        assertEquals(0, oddH % 2)
        assertTrue(oddW in 160..720)
        assertTrue(oddH in 160..1_280)
    }

    @Test
    fun projectionStopCallbackDoesNotRecurseWhenStopProjectionReenters() {
        val sandbox = Files.createTempDirectory("stitcher-capture-reentrant").toFile()
        try {
            val env =
                FakeCaptureEnvironment(
                    sandbox,
                    invokeStopCallbackInsideStopProjection = true,
                )
            val capture = AndroidScreenCapture(env)
            val captureId =
                capture.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())["captureId"]
                    as String

            val result = capture.stop(captureId)
            assertTrue(File(result["localPath"] as String).isFile)
            assertEquals(1, env.events.count { it == "recorder:stop" })
            assertEquals(1, env.events.count { it == "projection:stop" })
            assertEquals(1, env.events.count { it == "foreground:stop" })
            assertTrue(
                env.events.indexOf("projection:unregisterCallback") <
                    env.events.indexOf("projection:stop"),
            )
        } finally {
            sandbox.deleteRecursively()
        }
    }

    @Test
    fun autoStoppedStaleSessionAllowsNextStartAndCleansUpStaleFile() {
        val sandbox = Files.createTempDirectory("stitcher-capture-stale").toFile()
        try {
            val env = FakeCaptureEnvironment(sandbox)
            val capture = AndroidScreenCapture(env)
            val firstId =
                capture.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())["captureId"]
                    as String
            val firstFile = File(env.cacheDirectory(), "$firstId.mp4")
            assertTrue(firstFile.isFile)

            // Max-duration timer finishes the session without Dart calling stop().
            env.triggerTimer()
            assertTrue(capture.canStart())

            // Starting a second capture cleans up the stale completed session cleanly.
            val secondId =
                capture.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())["captureId"]
                    as String
            assertFalse(firstFile.exists())
            val secondResult = capture.stop(secondId)
            assertTrue(File(secondResult["localPath"] as String).isFile)
            assertTrue(capture.canStart())
        } finally {
            sandbox.deleteRecursively()
        }
    }

    @Test
    fun recorderStopFailureDeletesCorruptMp4AndThrowsLiveCaptureFailed() {
        val sandbox = Files.createTempDirectory("stitcher-capture-corrupt").toFile()
        try {
            val env = FakeCaptureEnvironment(sandbox, failRecorderStop = true)
            val capture = AndroidScreenCapture(env)
            val captureId =
                capture.startWithConsent(Activity.RESULT_OK, "consent", defaultOptions())["captureId"]
                    as String
            val staged = File(env.cacheDirectory(), "$captureId.mp4")
            assertTrue(staged.isFile)

            assertHostError(AndroidMediaErrorCode.LIVE_CAPTURE_FAILED) {
                capture.stop(captureId)
            }
            assertFalse(staged.exists())
            assertTrue(capture.canStart())
            assertTrue(env.events.contains("recorder:release"))
            assertTrue(env.events.contains("display:release"))
            assertTrue(env.events.contains("projection:stop"))
            assertTrue(env.events.contains("foreground:stop"))
        } finally {
            sandbox.deleteRecursively()
        }
    }

    private fun defaultOptions(): AndroidScreenCapture.Options =
        AndroidScreenCapture.Options(
            maxDurationMillis = 60_000L,
            framesPerSecond = 30,
            maxWidth = 1_080,
            maxHeight = 1_920,
            includeAudio = false,
        )

    private fun assertHostError(
        expectedCode: String,
        block: () -> Unit,
    ): HostBridgeException {
        try {
            block()
            fail("Expected HostBridgeException($expectedCode)")
        } catch (error: HostBridgeException) {
            assertEquals(expectedCode, error.code)
            return error
        }
        throw AssertionError("Unreachable")
    }

    private class FakeCaptureEnvironment(
        private val sandbox: File,
        private val writeNonEmptyOutput: Boolean = true,
        private val failNullDisplay: Boolean = false,
        private val failRecorderStart: Boolean = false,
        private val failRecorderStop: Boolean = false,
        private val invokeStopCallbackInsideStopProjection: Boolean = false,
        private val onAcquireHook: (() -> Unit)? = null,
    ) : CaptureEnvironment {
        val events: MutableList<String> = Collections.synchronizedList(mutableListOf<String>())
        var configuredWidth = 0
        var configuredHeight = 0

        private var stopCallback: (() -> Unit)? = null
        private var lastStopCallback: (() -> Unit)? = null
        private var timerAction: (() -> Unit)? = null
        private var unexpectedStopCallback: (() -> Unit)? = null
        private val activeLease = AtomicBoolean(false)
        private val stopCount = AtomicInteger(0)

        fun triggerProjectionStop() {
            stopCallback?.invoke()
        }

        fun triggerTimer() {
            timerAction?.invoke()
        }

        fun triggerServiceUnexpectedStop() {
            activeLease.set(false)
            unexpectedStopCallback?.invoke()
        }

        override fun ensureMediaProjectionSupported() = Unit

        override fun acquireProjection(
            requestId: String,
            resultCode: Int,
            consentToken: Any,
            cancellation: AtomicBoolean,
            onServiceUnexpectedStop: () -> Unit,
        ): CaptureProjectionLease {
            events += "foreground:start"
            events += "foreground:entered"
            activeLease.set(true)
            unexpectedStopCallback = onServiceUnexpectedStop
            onAcquireHook?.invoke()
            events += "projection:acquire"
            val session =
                object : CaptureProjectionSession {
                    override fun registerStopCallback(onProjectionStopped: () -> Unit) {
                        events += "projection:registerCallback"
                        stopCallback = onProjectionStopped
                        lastStopCallback = onProjectionStopped
                    }

                    override fun unregisterStopCallback() {
                        events += "projection:unregisterCallback"
                        stopCallback = null
                    }

                    override fun createVirtualDisplay(
                        width: Int,
                        height: Int,
                        densityDpi: Int,
                        surface: Any?,
                    ): CaptureVirtualDisplay? {
                        events += "projection:createVirtualDisplay"
                        if (failNullDisplay) return null
                        return CaptureVirtualDisplay { events += "display:release" }
                    }

                    override fun stopProjection() {
                        events += "projection:stop"
                        if (invokeStopCallbackInsideStopProjection) {
                            lastStopCallback?.invoke()
                        }
                    }
                }
            return object : CaptureProjectionLease {
                override val projection: CaptureProjectionSession = session

                override fun isActive(): Boolean = activeLease.get()

                override fun stopForegroundService() {
                    if (stopCount.incrementAndGet() == 1) {
                        activeLease.set(false)
                        events += "foreground:stop"
                    }
                }
            }
        }

        override fun cancelPendingAcquisition(requestId: String) {
            events += "foreground:cancelPending:$requestId"
        }

        override fun displayMetrics(): CaptureDisplayMetrics =
            CaptureDisplayMetrics(widthPixels = 1_080, heightPixels = 2_400, densityDpi = 420)

        override fun cacheDirectory(): File = File(sandbox, "live-captures")

        override fun createMediaRecorder(): CaptureMediaRecorder =
            object : CaptureMediaRecorder {
                override val surface: Any = "fake-surface"
                private var outputPath: String? = null

                override fun configure(
                    width: Int,
                    height: Int,
                    framesPerSecond: Int,
                    bitRate: Int,
                    outputPath: String,
                ) {
                    events += "recorder:configure"
                    configuredWidth = width
                    configuredHeight = height
                    this.outputPath = outputPath
                }

                override fun prepare() {
                    events += "recorder:prepare"
                    outputPath?.let { path ->
                        File(path).writeBytes(ByteArray(0))
                    }
                }

                override fun start() {
                    events += "recorder:start"
                    if (failRecorderStart) {
                        throw IllegalStateException("recorder start failed")
                    }
                    if (writeNonEmptyOutput) {
                        outputPath?.let { path ->
                            File(path).writeBytes(byteArrayOf(0, 0, 0, 24, 102, 116, 121, 112))
                        }
                    }
                }

                override fun stop() {
                    events += "recorder:stop"
                    if (failRecorderStop) {
                        throw RuntimeException("stop failed on short/corrupt recording")
                    }
                }

                override fun reset() {
                    events += "recorder:reset"
                }

                override fun release() {
                    events += "recorder:release"
                }
            }

        override fun createTimer(): CaptureTimer =
            object : CaptureTimer {
                override fun schedule(delayMillis: Long, action: () -> Unit): CaptureTimerHandle {
                    events += "timer:schedule"
                    timerAction = action
                    return CaptureTimerHandle {
                        events += "timer:cancel"
                        timerAction = null
                    }
                }
            }
    }
}
