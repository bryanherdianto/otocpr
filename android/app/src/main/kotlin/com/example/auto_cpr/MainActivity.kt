package com.example.auto_cpr

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val modelImport by lazy { LocalAiModelImport(this) }
    private var permissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "otocpr/local_ai_model")
            .setMethodCallHandler { call, result ->
                when {
                    call.method != "importModel" -> result.notImplemented()
                    Build.VERSION.SDK_INT < Build.VERSION_CODES.R ->
                        result.error("unsupported", "Chat lokal memerlukan Android 11 atau lebih baru.", null)
                    else -> modelImport.pick(result)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "otocpr/bluetooth")
            .setMethodCallHandler { call, result ->
                if (call.method != "requestPermissions") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val permissions = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
                } else {
                    arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
                }
                val missing = permissions.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
                when {
                    missing.isEmpty() -> result.success(true)
                    permissionResult != null -> result.error("permission_pending", "Permission request in progress", null)
                    else -> {
                        permissionResult = result
                        requestPermissions(missing.toTypedArray(), bluetoothPermissionRequest)
                    }
                }
            }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!modelImport.handleResult(requestCode, resultCode, data)) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == bluetoothPermissionRequest) {
            permissionResult?.success(grantResults.isNotEmpty() && grantResults.all {
                it == PackageManager.PERMISSION_GRANTED
            })
            permissionResult = null
        }
    }

    private companion object {
        const val bluetoothPermissionRequest = 6037
    }
}