package io.github.mneme_verse.mneme

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Foreground service with `microphone` type that keeps audio capture and
 * offline speech recognition alive when the screen dims, locks, or the user
 * switches apps during recitation.
 */
class RecitationForegroundService : Service() {

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopGracefully()
            return START_NOT_STICKY
        }

        val title = intent?.getStringExtra(EXTRA_TITLE) ?: DEFAULT_TITLE
        val text = intent?.getStringExtra(EXTRA_TEXT) ?: DEFAULT_TEXT

        ensureChannel(this)
        val notification = buildNotification(this, title, text)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
            // Best-effort: e.g. RECORD_AUDIO revoked or Android 14+ FGS restriction.
            stopGracefully()
            return START_NOT_STICKY
        }
        if (stopPending) {
            stopGracefully()
            return START_NOT_STICKY
        }
        isRunning = true
        isStartRequested = false
        acquireWakeLock()
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        isStartRequested = false
        stopPending = false
        releaseWakeLock()
        super.onDestroy()
    }

    private fun stopGracefully() {
        isRunning = false
        isStartRequested = false
        stopPending = false
        releaseWakeLock()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    private fun acquireWakeLock() {
        try {
            val existing = wakeLock
            if (existing == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                val lock = pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "mneme:recitation_service",
                )
                lock.setReferenceCounted(false)
                lock.acquire(WAKE_LOCK_TIMEOUT_MS)
                wakeLock = lock
            } else {
                existing.acquire(WAKE_LOCK_TIMEOUT_MS)
            }
        } catch (_: Exception) {
            // Best-effort: foreground service still protects mic access without a wake lock.
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.let { lock ->
                if (lock.isHeld) {
                    lock.release()
                }
            }
        } catch (_: Exception) {
            // Ignore release errors on teardown.
        } finally {
            wakeLock = null
        }
    }

    companion object {
        private const val CHANNEL_ID = "mneme_recitation"
        private const val CHANNEL_NAME = "Recitation"
        private const val NOTIFICATION_ID = 1002
        private const val WAKE_LOCK_TIMEOUT_MS = 30L * 60L * 1000L

        const val ACTION_START = "io.github.mneme_verse.mneme.action.START_RECITATION"
        const val ACTION_STOP = "io.github.mneme_verse.mneme.action.STOP_RECITATION"

        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"

        private const val DEFAULT_TITLE = "Mneme"
        private const val DEFAULT_TEXT = "Listening to recitation…"

        @Volatile
        var isRunning: Boolean = false
            private set

        @Volatile
        private var isStartRequested: Boolean = false

        @Volatile
        private var stopPending: Boolean = false

        fun start(
            context: Context,
            title: String,
            text: String,
        ) {
            stopPending = false
            isStartRequested = true
            val intent = Intent(context, RecitationForegroundService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_TEXT, text)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            if (!isRunning && !isStartRequested) return
            stopPending = true
            isStartRequested = false
            if (isRunning) {
                val intent = Intent(context, RecitationForegroundService::class.java)
                context.stopService(intent)
                isRunning = false
            }
        }

        private fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val manager =
                    context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                if (manager.getNotificationChannel(CHANNEL_ID) == null) {
                    val channel = NotificationChannel(
                        CHANNEL_ID,
                        CHANNEL_NAME,
                        NotificationManager.IMPORTANCE_LOW,
                    ).apply {
                        setShowBadge(false)
                    }
                    manager.createNotificationChannel(channel)
                }
            }
        }

        private fun buildNotification(
            context: Context,
            title: String,
            text: String,
        ): Notification {
            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val contentIntent = PendingIntent.getActivity(
                context,
                1,
                launchIntent,
                pendingFlags,
            )

            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                builder.setForegroundServiceBehavior(
                    Notification.FOREGROUND_SERVICE_IMMEDIATE,
                )
            }

            return builder
                .setSmallIcon(android.R.drawable.ic_btn_speak_now)
                .setContentTitle(title)
                .setContentText(text)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setContentIntent(contentIntent)
                .build()
        }
    }
}
