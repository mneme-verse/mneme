package io.github.mneme_verse.mneme

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.TimeZone

class MainActivity : FlutterActivity() {
    private var audioPlayer: RecitationAudioPlayer? = null
    private var importChannel: MethodChannel? = null
    private var pendingFilePickResult: MethodChannel.Result? = null
    private var pendingSharePayload: Map<String, Any?>? = null
    private var notificationPermissionRequested = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        intent?.let { handleIncomingIntent(it, notifyFlutter = false) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent, notifyFlutter = true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DOWNLOAD_SERVICE_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    requestNotificationsPermissionIfNeeded()
                    val title = call.argument<String>("title") ?: "Mneme"
                    val text = call.argument<String>("text") ?: "Downloading offline resources…"
                    val received = (call.argument<Number>("receivedBytes") ?: 0).toLong()
                    val total = (call.argument<Number>("totalBytes") ?: 0).toLong()
                    try {
                        DownloadForegroundService.start(
                            applicationContext,
                            title,
                            text,
                            received,
                            total,
                        )
                    } catch (_: Exception) {
                        // Best-effort: e.g. Android 12+ background start restriction.
                    }
                    result.success(null)
                }
                "update" -> {
                    val title = call.argument<String>("title") ?: "Mneme"
                    val text = call.argument<String>("text") ?: "Downloading offline resources…"
                    val received = (call.argument<Number>("receivedBytes") ?: 0).toLong()
                    val total = (call.argument<Number>("totalBytes") ?: 0).toLong()
                    try {
                        DownloadForegroundService.updateNotification(
                            applicationContext,
                            title,
                            text,
                            received,
                            total,
                        )
                    } catch (_: Exception) {
                        // Best-effort notification update.
                    }
                    result.success(null)
                }
                "stop" -> {
                    try {
                        DownloadForegroundService.stop(applicationContext)
                    } catch (_: Exception) {
                        // Best-effort stop.
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            RECITATION_SERVICE_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    requestNotificationsPermissionIfNeeded()
                    val title = call.argument<String>("title") ?: "Mneme"
                    val text = call.argument<String>("text") ?: "Listening to recitation…"
                    try {
                        RecitationForegroundService.start(
                            applicationContext,
                            title,
                            text,
                        )
                    } catch (_: Exception) {
                        // Best-effort: e.g. Android 12+ background start restriction.
                    }
                    result.success(null)
                }
                "stop" -> {
                    try {
                        RecitationForegroundService.stop(applicationContext)
                    } catch (_: Exception) {
                        // Best-effort stop.
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        val audioChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            AUDIO_PLAYER_CHANNEL,
        )
        val player = RecitationAudioPlayer(audioChannel)
        audioPlayer = player
        audioChannel.setMethodCallHandler(player::handleMethodCall)

        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            IMPORT_CHANNEL,
        )
        importChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pickTextFile" -> launchTextFilePicker(result)
                "getInitialShare" -> {
                    val payload = pendingSharePayload
                    pendingSharePayload = null
                    result.success(payload)
                }
                "openAppSettings" -> {
                    try {
                        val intent = Intent(
                            android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.fromParts("package", packageName, null),
                        )
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "openExternalUrl" -> {
                    val rawUrl = call.argument<String>("url")
                    val uri = rawUrl?.let { Uri.parse(it) }
                    val scheme = uri?.scheme?.lowercase()
                    if (uri == null || (scheme != "http" && scheme != "https" && scheme != "mailto")) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        val intent = if (scheme == "mailto") {
                            Intent(Intent.ACTION_SENDTO, uri)
                        } else {
                            Intent(Intent.ACTION_VIEW, uri).apply {
                                addCategory(Intent.CATEGORY_BROWSABLE)
                            }
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "getLocalTimeZone" -> {
                    result.success(TimeZone.getDefault().id)
                }
                "getDeviceDiagnosticsInfo" -> {
                    val release = Build.VERSION.RELEASE?.trim().orEmpty()
                    val osVersion = if (release.isNotEmpty()) {
                        "Android $release (API ${Build.VERSION.SDK_INT})"
                    } else {
                        "Android (API ${Build.VERSION.SDK_INT})"
                    }
                    val vendor = Build.MANUFACTURER?.trim().orEmpty()
                        .ifEmpty { Build.BRAND?.trim().orEmpty() }
                    val model = Build.MODEL?.trim().orEmpty()
                    val deviceModel = when {
                        vendor.isEmpty() && model.isEmpty() -> "unknown"
                        vendor.isEmpty() -> model
                        model.isEmpty() -> vendor
                        model.startsWith(vendor, ignoreCase = true) -> model
                        else -> "$vendor $model"
                    }
                    result.success(
                        mapOf(
                            "appVersion" to readAppVersion(),
                            "osVersion" to osVersion,
                            "deviceModel" to deviceModel,
                            "brand" to Build.BRAND,
                            "manufacturer" to Build.MANUFACTURER,
                            "model" to Build.MODEL,
                            "androidVersion" to Build.VERSION.RELEASE,
                            "sdkInt" to Build.VERSION.SDK_INT,
                            "supportedAbis" to Build.SUPPORTED_ABIS.toList(),
                            "timeZoneId" to TimeZone.getDefault().id,
                        ),
                    )
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun launchTextFilePicker(result: MethodChannel.Result) {
        if (pendingFilePickResult != null) {
            result.error("picker_active", "File picker is already open.", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                arrayOf("text/plain", "text/markdown", "text/x-markdown"),
            )
        }
        pendingFilePickResult = result
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQUEST_PICK_TEXT_FILE)
        } catch (e: Exception) {
            pendingFilePickResult = null
            result.error("picker_failed", e.message, null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_PICK_TEXT_FILE) return
        val callback = pendingFilePickResult ?: return
        pendingFilePickResult = null
        if (resultCode != Activity.RESULT_OK) {
            callback.success(null)
            return
        }
        val uri = data?.data
        if (uri == null) {
            callback.success(null)
            return
        }
        try {
            val payload = readTextUri(uri)
            if (payload == null) {
                callback.error("file_read_failed", "Could not read selected file.", null)
            } else {
                callback.success(payload)
            }
        } catch (e: IllegalArgumentException) {
            callback.error("file_too_large", e.message, null)
        } catch (e: Exception) {
            callback.error("file_read_failed", e.message, null)
        }
    }

    private fun handleIncomingIntent(intent: Intent, notifyFlutter: Boolean) {
        val payload = extractSharePayload(intent) ?: return
        val channel = importChannel
        if (notifyFlutter && channel != null) {
            channel.invokeMethod("onShareReceived", payload)
        } else {
            pendingSharePayload = payload
        }
    }

    private fun extractSharePayload(intent: Intent): Map<String, Any?>? {
        return when (intent.action) {
            Intent.ACTION_SEND -> {
                val streamUri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                }
                if (streamUri != null) {
                    return try {
                        readTextUri(streamUri)?.plus("kind" to "file")
                    } catch (_: Exception) {
                        null
                    }
                }
                val text = intent.getStringExtra(Intent.EXTRA_TEXT)
                    ?: return null
                if (text.isBlank()) return null
                val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)
                mapOf(
                    "kind" to "text",
                    "text" to text,
                    "subject" to subject,
                )
            }
            Intent.ACTION_VIEW -> {
                val uri = intent.data ?: return null
                try {
                    readTextUri(uri)?.plus("kind" to "file")
                } catch (_: Exception) {
                    null
                }
            }
            else -> null
        }
    }

    private fun readTextUri(uri: Uri): Map<String, Any?>? {
        val name = queryDisplayName(uri) ?: "imported.txt"
        contentResolver.openInputStream(uri)?.use { stream ->
            val buffer = ByteArrayOutputStream()
            val chunk = ByteArray(8192)
            var total = 0
            while (true) {
                val read = stream.read(chunk)
                if (read <= 0) break
                total += read
                if (total > MAX_IMPORT_BYTES) {
                    throw IllegalArgumentException("File is too large (max 5 MB).")
                }
                buffer.write(chunk, 0, read)
            }
            return mapOf(
                "name" to name,
                "bytes" to buffer.toByteArray(),
            )
        }
        return null
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) cursor.getString(idx) else null
                    } else {
                        null
                    }
                }
        } catch (_: Exception) {
            uri.lastPathSegment
        }
    }

    private fun requestNotificationsPermissionIfNeeded() {
        if (notificationPermissionRequested) return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        notificationPermissionRequested = true
        try {
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                requestPermissions(
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    REQUEST_POST_NOTIFICATIONS,
                )
            }
        } catch (_: Exception) {
            // Best-effort: service notifications are optional on Android 13+.
        }
    }

    private fun readAppVersion(): String? {
        return try {
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getPackageInfo(
                    packageName,
                    PackageManager.PackageInfoFlags.of(0),
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageInfo(packageName, 0)
            }
            val versionName = info.versionName?.trim().orEmpty()
            if (versionName.isEmpty()) return null
            val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                info.versionCode.toLong()
            }
            "$versionName+$versionCode"
        } catch (_: Exception) {
            null
        }
    }

    override fun onDestroy() {
        audioPlayer?.release()
        audioPlayer = null
        importChannel?.setMethodCallHandler(null)
        importChannel = null
        super.onDestroy()
    }

    companion object {
        private const val DOWNLOAD_SERVICE_CHANNEL = "io.github.mneme_verse.mneme/download_service"
        private const val RECITATION_SERVICE_CHANNEL = "io.github.mneme_verse.mneme/recitation_service"
        private const val AUDIO_PLAYER_CHANNEL = "io.github.mneme_verse.mneme/audio_player"
        private const val IMPORT_CHANNEL = "io.github.mneme_verse.mneme/import"
        private const val REQUEST_PICK_TEXT_FILE = 4107
        private const val REQUEST_POST_NOTIFICATIONS = 2002
        private const val MAX_IMPORT_BYTES = 5 * 1024 * 1024
    }
}
