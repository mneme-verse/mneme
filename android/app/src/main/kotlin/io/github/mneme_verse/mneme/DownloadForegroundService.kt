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
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager

/**
 * Foreground service that keeps the process and network sockets alive while
 * downloading offline corpora and speech models in the background.
 */
class DownloadForegroundService : Service() {

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopGracefully()
            return START_NOT_STICKY
        }

        val title = intent?.getStringExtra(EXTRA_TITLE) ?: DEFAULT_TITLE
        val text = intent?.getStringExtra(EXTRA_TEXT) ?: DEFAULT_TEXT
        val received = intent?.getLongExtra(EXTRA_RECEIVED_BYTES, 0L) ?: 0L
        val total = intent?.getLongExtra(EXTRA_TOTAL_BYTES, 0L) ?: 0L

        ensureChannel(this)
        val notification = buildNotification(this, title, text, received, total)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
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

    override fun onTimeout(startId: Int, fgsType: Int) {
        // Android 15+ dataSync foreground service timeout safeguard.
        stopGracefully()
    }

    override fun onDestroy() {
        pendingStopRunnable?.let { mainHandler.removeCallbacks(it) }
        pendingStopRunnable = null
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
                    "mneme:download_service",
                )
                lock.setReferenceCounted(false)
                lock.acquire(WAKE_LOCK_TIMEOUT_MS)
                wakeLock = lock
            } else {
                existing.acquire(WAKE_LOCK_TIMEOUT_MS)
            }
        } catch (_: Exception) {
            // Best-effort: foreground service still protects sockets without a wake lock.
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
        private const val CHANNEL_ID = "mneme_downloads"
        private const val CHANNEL_NAME = "Downloads"
        private const val NOTIFICATION_ID = 1001
        private const val WAKE_LOCK_TIMEOUT_MS = 30L * 60L * 1000L
        private const val STOP_GRACE_MS = 2000L

        const val ACTION_START = "io.github.mneme_verse.mneme.action.START_DOWNLOAD"
        const val ACTION_STOP = "io.github.mneme_verse.mneme.action.STOP_DOWNLOAD"

        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"
        const val EXTRA_RECEIVED_BYTES = "received_bytes"
        const val EXTRA_TOTAL_BYTES = "total_bytes"

        private const val DEFAULT_TITLE = "Mneme"
        private const val DEFAULT_TEXT = "Downloading offline resources…"

        private val mainHandler = Handler(Looper.getMainLooper())

        @Volatile
        private var pendingStopRunnable: Runnable? = null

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
            receivedBytes: Long,
            totalBytes: Long,
        ) {
            pendingStopRunnable?.let { mainHandler.removeCallbacks(it) }
            pendingStopRunnable = null
            stopPending = false
            if (isRunning) {
                updateNotification(context, title, text, receivedBytes, totalBytes)
                return
            }
            isStartRequested = true
            val intent = Intent(context, DownloadForegroundService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_TEXT, text)
                putExtra(EXTRA_RECEIVED_BYTES, receivedBytes)
                putExtra(EXTRA_TOTAL_BYTES, totalBytes)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun updateNotification(
            context: Context,
            title: String,
            text: String,
            receivedBytes: Long,
            totalBytes: Long,
        ) {
            if (!isRunning) return
            ensureChannel(context)
            val manager =
                context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val notification = buildNotification(context, title, text, receivedBytes, totalBytes)
            manager.notify(NOTIFICATION_ID, notification)
        }

        fun stop(context: Context) {
            if (!isRunning && !isStartRequested) return
            pendingStopRunnable?.let { mainHandler.removeCallbacks(it) }
            val appContext = context.applicationContext
            val runnable = Runnable {
                pendingStopRunnable = null
                if (!isRunning && !isStartRequested) return@Runnable
                stopPending = true
                isStartRequested = false
                if (isRunning) {
                    val intent = Intent(appContext, DownloadForegroundService::class.java)
                    appContext.stopService(intent)
                    isRunning = false
                }
            }
            pendingStopRunnable = runnable
            mainHandler.postDelayed(runnable, STOP_GRACE_MS)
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
            receivedBytes: Long,
            totalBytes: Long,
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
                0,
                launchIntent,
                pendingFlags,
            )

            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }

            builder
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(title)
                .setContentText(text)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setContentIntent(contentIntent)

            if (totalBytes > 0L) {
                val percent = ((receivedBytes * 100L) / totalBytes).coerceIn(0L, 100L).toInt()
                builder.setProgress(100, percent, false)
            } else {
                builder.setProgress(0, 0, true)
            }

            return builder.build()
        }
    }
}
