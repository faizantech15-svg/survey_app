package __PACKAGE__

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
import android.os.Process

/**
 * Keeps the GNSS receiver (Bluetooth / USB) and the NTRIP / CORS socket alive
 * while the app is minimised or the Home button is pressed.
 *
 * - Foreground service (ongoing notification) + PARTIAL_WAKE_LOCK.
 * - Everything is released and the process is stopped ONLY when the user
 *   swipes the app away from Recent Apps (onTaskRemoved).
 *
 * DATA SAFETY: Dart already saved the survey (points, track, layers, public
 * Documents/MF_PLUS backup) when the app went to the background, and the track
 * is auto-saved within ~1.5 s of every new vertex. On swipe-away the process is
 * therefore NOT killed instantly: a short grace period lets any write that is
 * still in flight (SharedPreferences / MediaStore) finish first.
 */
class SurveyForegroundService : Service() {

    companion object {
        const val ACTION_START = "com.mfplus.survey.action.START_GNSS_SERVICE"
        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"

        private const val CHANNEL_ID = "mfplus_gnss_service"
        private const val NOTIFICATION_ID = 7101
        private const val WAKELOCK_TAG = "mfplus:gnss_rtk"

        @Volatile
        var isRunning: Boolean = false

        /** Set by MainActivity.onCreate / onDestroy. */
        @Volatile
        var activityAlive: Boolean = false

        val activeSaves = java.util.concurrent.atomic.AtomicInteger(0)

        private const val KILL_GRACE_MS = 1500L
    }

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "M.F PLUS RTK Survey"
        val text = intent?.getStringExtra(EXTRA_TEXT) ?: "GNSS / Base Station running in background"

        val notification = buildNotification(title, text)
        if (!enterForeground(notification)) {
            // Could not become a foreground service (missing permission etc.)
            isRunning = false
            stopSelf()
            return START_NOT_STICKY
        }
        acquireWakeLock()
        isRunning = true
        // NOT_STICKY: if Android kills the process, the Dart connections are
        // gone as well, so a restarted empty service would be misleading.
        return START_NOT_STICKY
    }

    /** User swiped the app away from Recent Apps: disconnect everything. */
    override fun onTaskRemoved(rootIntent: Intent?) {
        releaseWakeLock()
        isRunning = false
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(Service.STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (e: Exception) {
        }
        stopSelf()
        super.onTaskRemoved(rootIntent)
        // Ends Bluetooth / USB / NTRIP sockets that live inside this process,
        // but only after a grace period so in-flight saves can complete, and
        // never if the user already re-opened the app in the meantime.
        val handler = Handler(Looper.getMainLooper())
        var checks = 0
        fun scheduleKillCheck() {
            handler.postDelayed({
                checks++
                if (activityAlive) return@postDelayed
                if (activeSaves.get() <= 0 || checks >= 10) {
                    Process.killProcess(Process.myPid())
                } else {
                    scheduleKillCheck()
                }
            }, KILL_GRACE_MS)
        }
        scheduleKillCheck()
    }

    override fun onDestroy() {
        releaseWakeLock()
        isRunning = false
        super.onDestroy()
    }

    private fun enterForeground(notification: Notification): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return try {
                startForeground(NOTIFICATION_ID, notification)
                true
            } catch (e: Exception) {
                false
            }
        }
        val location = ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
        val device = ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        // Try the widest type first; fall back if a runtime prerequisite
        // (location / Bluetooth permission) is missing.
        val attempts = intArrayOf(location or device, location, device)
        for (type in attempts) {
            try {
                startForeground(NOTIFICATION_ID, notification, type)
                return true
            } catch (e: Exception) {
            }
        }
        return false
    }

    private fun buildNotification(title: String, text: String): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channel = NotificationChannel(
                CHANNEL_ID,
                "GNSS / Base Station Background Service",
                NotificationManager.IMPORTANCE_LOW
            )
            channel.description = "Keeps the RTK receiver and Base Station connection alive"
            channel.setShowBadge(false)
            nm.createNotificationChannel(channel)
        }

        val builder: Notification.Builder =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(this, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this)
            }

        builder
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)

        val launch = packageManager.getLaunchIntentForPackage(packageName)
        if (launch != null) {
            val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
            builder.setContentIntent(PendingIntent.getActivity(this, 0, launch, piFlags))
        }
        return builder.build()
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            val lock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKELOCK_TAG)
            lock.setReferenceCounted(false)
            lock.acquire()
            wakeLock = lock
        } catch (e: Exception) {
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.let { if (it.isHeld) it.release() }
        } catch (e: Exception) {
        }
        wakeLock = null
    }
}
