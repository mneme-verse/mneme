package com.mnemeverse.mneme

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var audioPlayer: RecitationAudioPlayer? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DOWNLOAD_SERVICE_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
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
    }

    override fun onDestroy() {
        audioPlayer?.release()
        audioPlayer = null
        super.onDestroy()
    }

    companion object {
        private const val DOWNLOAD_SERVICE_CHANNEL = "com.mnemeverse.mneme/download_service"
        private const val RECITATION_SERVICE_CHANNEL = "com.mnemeverse.mneme/recitation_service"
        private const val AUDIO_PLAYER_CHANNEL = "com.mnemeverse.mneme/audio_player"
    }
}
