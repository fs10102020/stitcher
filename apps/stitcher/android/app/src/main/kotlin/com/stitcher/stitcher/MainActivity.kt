package com.stitcher.stitcher

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private lateinit var androidMediaBridge: AndroidMediaBridge

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        androidMediaBridge = AndroidMediaBridge(this)
        androidMediaBridge.attach(flutterEngine)
        androidMediaBridge.handleIncomingIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (::androidMediaBridge.isInitialized) {
            androidMediaBridge.handleIncomingIntent(intent)
        }
    }

    override fun onStart() {
        super.onStart()
        if (::androidMediaBridge.isInitialized) androidMediaBridge.onForeground()
    }

    override fun onStop() {
        if (::androidMediaBridge.isInitialized) androidMediaBridge.onBackground()
        super.onStop()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (::androidMediaBridge.isInitialized) {
            androidMediaBridge.onRequestPermissionsResult(requestCode)
        }
    }

    @Deprecated("Android activity results are bridged for MediaStore consent.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (::androidMediaBridge.isInitialized) {
            androidMediaBridge.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun onDestroy() {
        if (::androidMediaBridge.isInitialized) androidMediaBridge.dispose()
        super.onDestroy()
    }
}
