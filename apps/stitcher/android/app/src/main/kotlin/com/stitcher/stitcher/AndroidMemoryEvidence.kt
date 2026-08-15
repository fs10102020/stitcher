package com.stitcher.stitcher

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import android.os.Debug
import android.os.Process
import java.io.File
import java.util.Locale

/**
 * Bounded, read-only diagnostics for the debug Android evidence target.
 *
 * These values are deliberately process and device measurements, not a product
 * telemetry API. The caller can only reach this object through the
 * debuggable-build and build-scoped-token checks in [AndroidMediaBridge].
 */
internal object AndroidMemoryEvidence {
    private const val SCHEMA_VERSION = 1
    private const val BYTES_PER_KIB = 1024L

    fun sample(
        context: Context,
        workload: String,
        phase: String,
        sampleIndex: Int,
    ): Map<String, Any?> {
        val processMemory = Debug.MemoryInfo().also { Debug.getMemoryInfo(it) }
        val runtime = Runtime.getRuntime()
        val activityManager =
            context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val deviceMemory = ActivityManager.MemoryInfo().also { activityManager.getMemoryInfo(it) }
        val procStatus = parseProcStatus(readProcStatus())

        return linkedMapOf(
            "schemaVersion" to SCHEMA_VERSION,
            "kind" to "android_memory_sample",
            "workload" to workload,
            "phase" to phase,
            "sampleIndex" to sampleIndex,
            "sampledAtEpochMillis" to System.currentTimeMillis(),
            "device" to
                linkedMapOf(
                    "manufacturer" to Build.MANUFACTURER,
                    "model" to Build.MODEL,
                    "device" to Build.DEVICE,
                    "product" to Build.PRODUCT,
                    "fingerprint" to Build.FINGERPRINT,
                    "sdkInt" to Build.VERSION.SDK_INT,
                    "release" to Build.VERSION.RELEASE,
                    "isEmulator" to isLikelyEmulator(),
                    "supportedAbis" to Build.SUPPORTED_ABIS.toList(),
                ),
            "process" to
                linkedMapOf(
                    "pid" to Process.myPid(),
                    "totalPssKiB" to processMemory.totalPss,
                    "dalvikPssKiB" to processMemory.dalvikPss,
                    "nativePssKiB" to processMemory.nativePss,
                    "otherPssKiB" to processMemory.otherPss,
                    "privateDirtyKiB" to processMemory.totalPrivateDirty,
                    "privateCleanKiB" to processMemory.totalPrivateClean,
                    "sharedDirtyKiB" to processMemory.totalSharedDirty,
                    "swapPssKiB" to
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            processMemory.totalSwappablePss
                        } else {
                            null
                        },
                    "nativeHeapAllocatedBytes" to Debug.getNativeHeapAllocatedSize(),
                    "runtimeHeapUsedBytes" to runtime.totalMemory() - runtime.freeMemory(),
                    "runtimeHeapCommittedBytes" to runtime.totalMemory(),
                    "runtimeHeapMaxBytes" to runtime.maxMemory(),
                    "vmRssBytes" to procStatus["vmRssBytes"],
                    "vmHwmBytes" to procStatus["vmHwmBytes"],
                ),
            "deviceMemory" to
                linkedMapOf(
                    "totalBytes" to deviceMemory.totalMem,
                    "availableBytes" to deviceMemory.availMem,
                    "thresholdBytes" to deviceMemory.threshold,
                    "lowMemory" to deviceMemory.lowMemory,
                ),
        )
    }

    /** Parses the small, stable subset of /proc/self/status needed by receipts. */
    internal fun parseProcStatus(content: String): Map<String, Long> {
        val result = linkedMapOf<String, Long>()
        for (line in content.lineSequence()) {
            val separator = line.indexOf(':')
            if (separator <= 0) continue
            val key = line.substring(0, separator)
            val fields = line.substring(separator + 1).trim().split(Regex("\\s+"))
            val value = fields.firstOrNull()?.toLongOrNull() ?: continue
            val bytes =
                when (fields.getOrNull(1)?.lowercase(Locale.ROOT)) {
                    "kb" -> value * BYTES_PER_KIB
                    null -> value
                    else -> continue
                }
            when (key) {
                "VmRSS" -> result["vmRssBytes"] = bytes
                "VmHWM" -> result["vmHwmBytes"] = bytes
            }
        }
        return result
    }

    internal fun isLikelyEmulator(
        rawFingerprint: String = Build.FINGERPRINT,
        rawModel: String = Build.MODEL,
        rawProduct: String = Build.PRODUCT,
    ): Boolean {
        val fingerprint = rawFingerprint.lowercase(Locale.ROOT)
        val model = rawModel.lowercase(Locale.ROOT)
        val product = rawProduct.lowercase(Locale.ROOT)
        return fingerprint.startsWith("generic") ||
            fingerprint.contains("emulator") ||
            fingerprint.contains("goldfish") ||
            model.contains("google_sdk") ||
            model.contains("emulator") ||
            model.contains("android sdk built for") ||
            product.contains("sdk") ||
            product.contains("emulator") ||
            product.contains("simulator")
    }

    private fun readProcStatus(): String =
        runCatching { File("/proc/self/status").readText() }.getOrDefault("")
}
