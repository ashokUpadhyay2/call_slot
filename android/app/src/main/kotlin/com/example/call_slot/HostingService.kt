package com.example.call_slot

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log

/**
 * Keeps the app running while the admin hosts a room, so guests can still
 * find and join it with the app in the background or the screen off.
 *
 * The room itself (HTTP + WebSocket server, Bonjour record) lives in Dart.
 * Without this, Android freezes a backgrounded app's process within seconds
 * (and Doze cuts its network), so the room stops answering. A foreground
 * service, with its ongoing notification, keeps the process, CPU and Wi-Fi
 * awake until the room closes.
 */
class HostingService : Service() {
    companion object {
        private const val TAG = "CallSlot"
        private const val CHANNEL_ID = "hosting"
        private const val NOTIFICATION_ID = 47820
        private const val EXTRA_NAME = "name"

        /** True while the service is in the foreground keeping the room up. */
        @Volatile
        var running = false
            private set

        /**
         * Must be called while the app is in the foreground (Android 12+
         * refuses to start foreground services from the background).
         * Returns false when the system refused.
         */
        fun start(context: Context, roomName: String): Boolean {
            val intent = Intent(context, HostingService::class.java).putExtra(EXTRA_NAME, roomName)
            return try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                true
            } catch (e: Exception) {
                Log.w(TAG, "Couldn't start the hosting service", e)
                false
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, HostingService::class.java))
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val name = intent?.getStringExtra(EXTRA_NAME).orEmpty()
        try {
            val notification = buildNotification(name)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Couldn't keep the room running in the background", e)
            running = false
            stopSelf()
            return START_NOT_STICKY
        }
        acquireLocks()
        running = true
        // If the process dies the room (in Dart) is gone with it; the app
        // offers to resume it on next launch, so don't restart on our own.
        return START_NOT_STICKY
    }

    /** The app was swiped away: the room went with it. */
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
    }

    override fun onDestroy() {
        running = false
        releaseLocks()
        super.onDestroy()
    }

    /** CPU and Wi-Fi stay up with the screen off, so guests get answers. */
    @SuppressLint("WakelockTimeout")
    private fun acquireLocks() {
        if (wakeLock == null) {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "CallSlot:hosting").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
        if (wifiLock == null) {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            @Suppress("DEPRECATION")
            wifiLock = wm.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "CallSlot:hosting").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
    }

    private fun releaseLocks() {
        try {
            wakeLock?.takeIf { it.isHeld }?.release()
        } catch (_: Exception) {
        }
        try {
            wifiLock?.takeIf { it.isHeld }?.release()
        } catch (_: Exception) {
        }
        wakeLock = null
        wifiLock = null
    }

    private fun buildNotification(roomName: String): Notification {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Hosting a room", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Shown while your room stays open in the background"
                    setShowBadge(false)
                }
            )
        }
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(
                this, 0, it, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
        }
        val title = if (roomName.isBlank()) "Your room is open" else "“$roomName” is open"
        return builder
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText("Guests can join while Call Slot is in the background.")
            .setContentIntent(open)
            .setOngoing(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_SERVICE)
            .build()
    }
}
