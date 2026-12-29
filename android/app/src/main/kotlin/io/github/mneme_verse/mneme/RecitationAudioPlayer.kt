package io.github.mneme_verse.mneme

import android.media.AudioAttributes
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Lightweight Android MediaPlayer bridge for post-recitation WAV playback.
 */
class RecitationAudioPlayer(private val channel: MethodChannel) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var mediaPlayer: MediaPlayer? = null
    private var activePlayerId: Int? = null
    private var completed: Boolean = false

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val playerId = call.argument<Int>("playerId")
        when (call.method) {
            "load" -> {
                val path = call.argument<String>("path")
                if (playerId == null || path.isNullOrBlank()) {
                    result.error("INVALID_ARGS", "Missing playerId or path", null)
                    return
                }
                load(playerId, path, result)
            }
            "play" -> {
                val player = mediaPlayer
                if (playerId == activePlayerId && player != null) {
                    try {
                        if (!player.isPlaying) {
                            if (completed) {
                                player.seekTo(0)
                                completed = false
                            }
                            player.start()
                        }
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("PLAY_ERROR", e.message, null)
                    }
                } else {
                    result.success(null)
                }
            }
            "pause" -> {
                val player = mediaPlayer
                if (playerId == activePlayerId && player != null) {
                    try {
                        if (player.isPlaying) {
                            player.pause()
                        }
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("PAUSE_ERROR", e.message, null)
                    }
                } else {
                    result.success(null)
                }
            }
            "seek" -> {
                val player = mediaPlayer
                val positionMs = (call.argument<Number>("positionMs") ?: 0).toInt()
                if (playerId == activePlayerId && player != null) {
                    try {
                        val clamped = positionMs.coerceIn(0, player.duration.coerceAtLeast(0))
                        completed = false
                        player.seekTo(clamped)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("SEEK_ERROR", e.message, null)
                    }
                } else {
                    result.success(null)
                }
            }
            "position" -> {
                val player = mediaPlayer
                if (playerId == activePlayerId && player != null) {
                    try {
                        result.success(
                            mapOf(
                                "isPlaying" to player.isPlaying,
                                "positionMs" to player.currentPosition.coerceAtLeast(0),
                                "durationMs" to player.duration.coerceAtLeast(0),
                            ),
                        )
                    } catch (_: Exception) {
                        result.success(
                            mapOf(
                                "isPlaying" to false,
                                "positionMs" to 0,
                                "durationMs" to 0,
                            ),
                        )
                    }
                } else {
                    result.success(
                        mapOf(
                            "isPlaying" to false,
                            "positionMs" to 0,
                            "durationMs" to 0,
                        ),
                    )
                }
            }
            "release" -> {
                if (playerId == null || playerId == activePlayerId) {
                    releaseInternal()
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun load(playerId: Int, path: String, result: MethodChannel.Result) {
        releaseInternal()
        var player: MediaPlayer? = null
        try {
            player = MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build(),
                )
                setDataSource(path)
                prepare()
                setOnCompletionListener {
                    if (activePlayerId == playerId) {
                        completed = true
                        mainHandler.post {
                            channel.invokeMethod(
                                "onComplete",
                                mapOf("playerId" to playerId),
                            )
                        }
                    }
                }
            }
            mediaPlayer = player
            activePlayerId = playerId
            completed = false
            result.success(player.duration.coerceAtLeast(0))
        } catch (e: Exception) {
            try {
                player?.release()
            } catch (_: Exception) {}
            releaseInternal()
            result.error("LOAD_ERROR", e.message, null)
        }
    }

    fun release() {
        releaseInternal()
    }

    private fun releaseInternal() {
        val player = mediaPlayer
        mediaPlayer = null
        activePlayerId = null
        completed = false
        if (player != null) {
            try {
                player.reset()
            } catch (_: Exception) {}
            try {
                player.release()
            } catch (_: Exception) {}
        }
    }
}
