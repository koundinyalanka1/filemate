package com.koundinyalanka.filemate

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.ClipData
import androidx.core.content.FileProvider
import java.io.File
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.Settings
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class BluetoothFileProvider : FileProvider()

class MainActivity : FlutterFragmentActivity() {
    private var pending: MethodChannel.Result? = null
    private var refusedBefore = false

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "filemate/bluetooth")
            .setMethodCallHandler { call, result ->
                try {
                    val files = call.argument<List<String>>("paths").orEmpty()
                    val single = files.size == 1
                    val action = if (single) Intent.ACTION_SEND else Intent.ACTION_SEND_MULTIPLE
                    val intent = Intent(action).apply {
                        type = "*/*"
                        setPackage("com.android.bluetooth")
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    when {
                        files.isEmpty() -> result.success(false)
                        call.method == "available" -> result.success(intent.resolveActivity(packageManager) != null)
                        call.method == "send" -> {
                            val uris = ArrayList(files.map {
                                FileProvider.getUriForFile(this, "$packageName.bluetooth.files", File(it))
                            })
                            intent.clipData = ClipData.newUri(contentResolver, "Filemate", uris.first()).apply {
                                uris.drop(1).forEach { addItem(ClipData.Item(it)) }
                            }
                            if (single) intent.putExtra(Intent.EXTRA_STREAM, uris.first())
                            else intent.putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                            startActivity(intent)
                            result.success(true)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("bluetooth", "Bluetooth sharing is unavailable. Try the Android share sheet.", null)
                }
            }
        MethodChannel(engine.dartExecutor.binaryMessenger, "filemate/storage")
            .setMethodCallHandler { call, result ->
                when {
                    call.method == "capacity" -> {
                        val path = call.arguments as? String
                        result.success(path?.let {
                            runCatching {
                                val volume = android.os.StatFs(it)
                                listOf(volume.totalBytes, volume.availableBytes)
                            }.getOrNull()
                        })
                    }
                    call.method == "restoreAccess" -> result.success(if (hasAccess()) sharedRoot() else null)
                    call.method != "requestAccess" -> result.notImplemented()
                    pending != null -> result.error("busy", "Request already open", null)
                    hasAccess() -> result.success(sharedRoot())
                    else -> {
                        pending = result
                        try {
                            askAccess()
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

    private fun askAccess() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                startActivityForResult(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, ownPage()), 731)
            } catch (e: ActivityNotFoundException) {
                // Some devices only have the list of all apps.
                startActivityForResult(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION), 731)
            }
        } else {
            refusedBefore = shouldShowRequestPermissionRationale(Manifest.permission.WRITE_EXTERNAL_STORAGE)
            requestPermissions(arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE,
                Manifest.permission.WRITE_EXTERNAL_STORAGE), 731)
        }
    }

    private fun ownPage() = Uri.parse("package:$packageName")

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
        if (code != 731) return
        // After repeated refusals Android answers without showing a prompt.
        // The app's page in Settings is then the only place to allow it.
        val blocked = results.isNotEmpty() && !hasAccess() && !refusedBefore &&
            !shouldShowRequestPermissionRationale(Manifest.permission.WRITE_EXTERNAL_STORAGE)
        if (!blocked) return finishRequest()
        try {
            startActivityForResult(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, ownPage()), 731)
        } catch (e: ActivityNotFoundException) {
            finishRequest()
        }
    }
}
