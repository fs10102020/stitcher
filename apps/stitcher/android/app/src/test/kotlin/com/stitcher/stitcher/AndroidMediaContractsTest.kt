package com.stitcher.stitcher

import java.io.File
import java.lang.reflect.Modifier
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidMediaContractsTest {
    @Test
    fun allThirtySevenNativeErrorCodesAreWireStableAndUnique() {
        val declaredCodes =
            AndroidMediaErrorCode::class.java.declaredFields
                .filter { Modifier.isStatic(it.modifiers) && it.type == String::class.java }
                .map { it.get(null) as String }

        assertEquals(37, declaredCodes.size)
        assertEquals(declaredCodes.size, declaredCodes.toSet().size)
        assertTrue(declaredCodes.all { it.matches(Regex("[a-z0-9_]+")) })
        assertEquals(
            "shared_images_limit_exceeded",
            AndroidMediaErrorCode.SHARED_IMAGES_LIMIT_EXCEEDED,
        )
        assertEquals(
            "live_capture_cancelled",
            AndroidMediaErrorCode.LIVE_CAPTURE_CANCELLED,
        )
    }

    @Test
    fun everyNativeErrorCodeHasExactParityWithDartAndroidAdapter() {
        val dartAdapter = findRepoFile("packages/stitcher_android/lib/stitcher_android.dart")
        assertNotNull("stitcher_android.dart must exist in the repository", dartAdapter)
        val dartSource = dartAdapter!!.readText()
        val enumBody =
            Regex("""enum AndroidMediaErrorCode \{([\s\S]*?);""")
                .find(dartSource)
                ?.groupValues
                ?.get(1)
        assertNotNull("AndroidMediaErrorCode enum must be declared in stitcher_android.dart", enumBody)

        val dartWireCodes =
            Regex("""\('([a-z0-9_]+)'\)""")
                .findAll(enumBody!!)
                .map { it.groupValues[1] }
                .toSet()

        val kotlinCodes =
            AndroidMediaErrorCode::class.java.declaredFields
                .filter { Modifier.isStatic(it.modifiers) && it.type == String::class.java }
                .map { it.get(null) as String }
                .toSet()

        assertEquals(37, kotlinCodes.size)
        val missingInDart = kotlinCodes - dartWireCodes
        assertTrue(
            "Kotlin error codes missing in Dart AndroidMediaErrorCode: $missingInDart",
            missingInDart.isEmpty(),
        )
    }

    @Test
    fun boundSharedUrisHandlesEmptyListsAndNegativeLimits() {
        val empty = boundSharedUris(emptyList(), 20)
        assertTrue(empty.accepted.isEmpty())
        assertEquals(0, empty.overflowCount)

        val negativeMax = boundSharedUris(emptyList(), -5)
        assertTrue(negativeMax.accepted.isEmpty())
        assertEquals(0, negativeMax.overflowCount)
    }

    @Test
    fun bridgeDispatchesLegacyExportPermissionCleansUpOnDisposeAndKeepsPhotoPermissionsReadOnly() {
        val bridgeFile =
            findRepoFile(
                "apps/stitcher/android/app/src/main/kotlin/com/stitcher/stitcher/AndroidMediaBridge.kt",
            )
        assertNotNull("AndroidMediaBridge.kt must exist", bridgeFile)
        val source = bridgeFile!!.readText()

        // MethodChannel dispatches ensureLegacyExportPermission and permission callback handles it.
        assertTrue(
            source.contains("\"ensureLegacyExportPermission\" -> ensureLegacyExportPermission(result)"),
        )
        assertTrue(source.contains("requestCode == REQUEST_LEGACY_EXPORT_PERMISSION"))

        // dispose() cancels pending legacy export permission result with HOST_DETACHED and clears it.
        val disposeBody =
            Regex("""fun dispose\(\) \{([\s\S]*?)\n    \}""")
                .find(source)
                ?.groupValues
                ?.get(1)
        assertNotNull("AndroidMediaBridge.dispose() must be defined", disposeBody)
        assertTrue(disposeBody!!.contains("pendingLegacyExportPermissionResult?.error("))
        assertTrue(disposeBody.contains("AndroidMediaErrorCode.HOST_DETACHED"))
        assertTrue(disposeBody.contains("pendingLegacyExportPermissionResult = null"))

        // requiredPhotoPermissions() must NEVER request WRITE_EXTERNAL_STORAGE (export-time only).
        val photoPermsBody =
            Regex("""private fun requiredPhotoPermissions\(\): Array<String> =([\s\S]*?)\n        \}""")
                .find(source)
                ?.groupValues
                ?.get(1)
        assertNotNull("requiredPhotoPermissions() must be defined", photoPermsBody)
        assertFalse(photoPermsBody!!.contains("WRITE_EXTERNAL_STORAGE"))
        assertTrue(photoPermsBody.contains("READ_MEDIA_IMAGES"))
        assertTrue(photoPermsBody.contains("READ_EXTERNAL_STORAGE"))
    }

    private fun findRepoFile(relativePath: String): File? {
        var current = File(System.getProperty("user.dir") ?: ".").absoluteFile
        repeat(6) {
            val candidate = File(current, relativePath)
            if (candidate.isFile) return candidate
            val parent = current.parentFile ?: return null
            if (parent == current) return null
            current = parent
        }
        return null
    }
}
