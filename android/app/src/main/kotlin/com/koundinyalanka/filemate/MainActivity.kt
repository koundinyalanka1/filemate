package com.koundinyalanka.filemate

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pending: MethodChannel.Result? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "filemate/storage")
            .setMethodCallHandler { call, result ->
                when {
                    call.method != "sharedStorage" -> result.notImplemented()
                    pending != null -> result.error("busy", "Request already open", null)
                    hasAccess() -> result.success(sharedRoot())
                    else -> {
                        pending = result
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                    Uri.parse("package:$packageName"))
                                startActivityForResult(intent, 731)
                            } else {
                                requestPermissions(arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE,
                                    Manifest.permission.WRITE_EXTERNAL_STORAGE), 731)
                            }
                        } catch (e: Exception) {
                            pending = null
                            result.error("storage", "Unable to open storage settings", null)
                        }
                    }
                }
            }
    }

    private fun hasAccess() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
        Environment.isExternalStorageManager()
    } else {
        checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
    }

    private fun sharedRoot() = Environment.getExternalStorageDirectory().absolutePath

    private fun finishRequest() {
        pending?.success(if (hasAccess()) sharedRoot() else null)
        pending = null
    }

    override fun onActivityResult(code: Int, status: Int, data: Intent?) {
        super.onActivityResult(code, status, data)
        if (code == 731) finishRequest()
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == 731) finishRequest()
    }
}
