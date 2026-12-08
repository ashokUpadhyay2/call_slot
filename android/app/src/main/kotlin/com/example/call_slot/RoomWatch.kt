package com.example.call_slot

import android.Manifest
import android.annotation.SuppressLint
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.bluetooth.BluetoothManager
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.os.Build
import android.os.SystemClock
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject

/**
 * Tells people when an admin opens a room nearby, with the app in the
 * background or swiped away (see lib/core/room_watch.dart).
 *
 * An admin's phone tags its room's Bluetooth advertisement with manufacturer
 * data: a version byte, a 3-byte admin tag and a 2-byte room tag. Here
 * Android is asked to scan for those tags on the app's behalf
 * ([BluetoothLeScanner.startScan] with a PendingIntent). It keeps scanning at
 * low power while the app isn't running and wakes [RoomWatchReceiver] when a
 * tag shows up, which posts one notification per room, naming the admin when
 * the app has seen them before. Admins the person muted are skipped. Nothing
 * in Flutter runs for that.
 *
 * Android stops such a scan when Bluetooth is turned off or the phone
 * restarts, so it's started again on boot, after updates, every 15 minutes or
 * so, and whenever the app comes back on screen. After each sighting the scan
 * rests for a minute: sitting near an open room would otherwise wake the app
 * every few seconds.
 *
 * Rooms opening on the same Wi-Fi arrive by push instead ([RoomPushService])
 * and go through [onRoomPushed]: the same rules and the same "seen" list, so
 * a room heard both ways is announced once.
 */
object RoomWatch {
    private const val TAG = "CallSlot"
    private const val PREFS = "room_watch"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_MUTED = "muted"
    private const val KEY_KNOWN = "known"
    private const val KEY_SELF = "self"
    private const val KEY_SEEN = "seen"
    private const val KEY_PAUSED_UNTIL = "pausedUntil"
    private const val KEY_LAST_START = "lastStart"

    private const val MANUFACTURER_ID = 0xFFFF
    private const val VERSION: Byte = 1

    /** Also where push notifications go (AndroidManifest.xml, default_notification_channel_id). */
    private const val CHANNEL_ID = "room_alerts"
    private const val NOTIFICATION_BASE = 48000

    const val ACTION_RESULTS = "com.example.call_slot.ROOM_WATCH_RESULTS"
    const val ACTION_RESUME = "com.example.call_slot.ROOM_WATCH_RESUME"
    const val ACTION_REFRESH = "com.example.call_slot.ROOM_WATCH_REFRESH"

    /** A room already told about (or seen in the app) isn't told about again for a day. */
    private const val SEEN_FOR_MS = 24 * 60 * 60 * 1000L

    /** How long the scan rests after a sighting. */
    private const val PAUSE_MS = 60 * 1000L

    /** Admin names remembered for alerts; the oldest are dropped beyond this. */
    private const val MAX_KNOWN = 200

    /** Set by [MainActivity]: no alerts while the app is on screen, it shows rooms itself. */
    @Volatile
    var appVisible = false

    private fun prefs(ctx: Context): SharedPreferences = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    // -------------------------------------------------------------------------
    // From the app

    /**
     * Whether to watch at all, who this phone's own admin tag is (its rooms
     * are never announced to itself) and which admins are muted. Restarts the
     * watch.
     */
    fun configure(context: Context, enabled: Boolean, self: Int, muted: List<Int>) {
        val ctx = context.applicationContext
        prefs(ctx).edit()
            .putBoolean(KEY_ENABLED, enabled)
            .putInt(KEY_SELF, self)
            .putString(KEY_MUTED, JSONArray(muted).toString())
            .remove(KEY_PAUSED_UNTIL)
            .apply()
        ensureChannel(ctx)
        sync(ctx, force = true)
    }

    /**
     * The "Room alerts" channel, made ahead of time (on every launch) so
     * push notifications that arrive with the app closed land in it and pop
     * up, instead of in Firebase's quiet fallback channel.
     */
    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Room alerts", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "When an admin opens a room"
            }
        )
    }

    /** The app saw this admin's name: alerts about their rooms can use it. */
    fun learn(context: Context, tag: Int, name: String) {
        val ctx = context.applicationContext
        if (name.isBlank()) return
        val known = known(ctx)
        if (known.optString(tag.toString()) == name) return
        // Re-added last, so the oldest come first when trimming.
        known.remove(tag.toString())
        known.put(tag.toString(), name)
        while (known.length() > MAX_KNOWN) {
            val oldest = known.keys().next()
            known.remove(oldest)
        }
        prefs(ctx).edit().putString(KEY_KNOWN, known.toString()).apply()
    }

    /** The person has seen this room in the app: no alert for it. */
    fun markSeen(context: Context, key: String) {
        val ctx = context.applicationContext
        val seen = seen(ctx)
        seen[key] = System.currentTimeMillis()
        saveSeen(ctx, seen)
    }

    /** What could keep alerts from arriving: "bluetooth" (on/off/denied/none), "notifications". */
    fun health(context: Context): Map<String, Any> {
        val ctx = context.applicationContext
        val adapter = (ctx.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter
        val bluetooth = when {
            adapter == null -> "none"
            !canScan(ctx) -> "denied"
            !adapter.isEnabled -> "off"
            else -> "on"
        }
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val notifications = Build.VERSION.SDK_INT < Build.VERSION_CODES.N || nm.areNotificationsEnabled()
        return mapOf("bluetooth" to bluetooth, "notifications" to notifications)
    }

    // -------------------------------------------------------------------------
    // Scanning

    /**
     * (Re)starts the watch, unless it's resting after a sighting ([force]
     * ignores that). Stops it when alerts are off.
     */
    fun sync(context: Context, force: Boolean = false) {
        val ctx = context.applicationContext
        val prefs = prefs(ctx)
        if (!prefs.getBoolean(KEY_ENABLED, false)) {
            stopScan(ctx)
            cancelAlarms(ctx)
            return
        }
        scheduleRefresh(ctx)
        if (!force && System.currentTimeMillis() < prefs.getLong(KEY_PAUSED_UNTIL, 0)) return
        prefs.edit().remove(KEY_PAUSED_UNTIL).apply()
        startScan(ctx)
    }

    /**
     * The app is back on screen: (re)start the watch, in case it couldn't
     * start before, e.g. "Nearby devices" was only just allowed or Bluetooth
     * was just turned on. At most once a minute, so the app's own scans
     * aren't throttled (Android allows 5 starts in 30 s).
     */
    fun ensure(context: Context) {
        val ctx = context.applicationContext
        if (System.currentTimeMillis() - prefs(ctx).getLong(KEY_LAST_START, 0) < 60_000) return
        sync(ctx)
    }

    private fun canScan(ctx: Context): Boolean {
        val permission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            Manifest.permission.BLUETOOTH_SCAN
        } else {
            Manifest.permission.ACCESS_FINE_LOCATION
        }
        return ctx.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
    }

    private fun scanner(ctx: Context): BluetoothLeScanner? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || !canScan(ctx)) return null
        val adapter = (ctx.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter ?: return null
        if (!adapter.isEnabled) return null
        return adapter.bluetoothLeScanner
    }

    private fun resultsIntent(ctx: Context): PendingIntent {
        val intent = Intent(ctx, RoomWatchReceiver::class.java).setAction(ACTION_RESULTS)
        // Mutable: Android adds the scan results to it.
        val mutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
        return PendingIntent.getBroadcast(ctx, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or mutable)
    }

    @SuppressLint("MissingPermission")
    private fun startScan(ctx: Context) {
        val scanner = scanner(ctx) ?: return // Retried on the next refresh or app visit.
        val pi = resultsIntent(ctx)
        try {
            scanner.stopScan(pi)
        } catch (_: Exception) {
        }
        // Only Call Slot rooms (their tag starts with the version byte), so
        // other Bluetooth devices nearby never wake the app.
        val filters = listOf(
            ScanFilter.Builder().setManufacturerData(MANUFACTURER_ID, byteArrayOf(VERSION), byteArrayOf(-1)).build()
        )
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_POWER).build()
        try {
            val code = scanner.startScan(filters, settings, pi)
            if (code == 0) {
                prefs(ctx).edit().putLong(KEY_LAST_START, System.currentTimeMillis()).apply()
            } else {
                Log.w(TAG, "Room watch couldn't start ($code)")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Room watch couldn't start", e)
        }
    }

    @SuppressLint("MissingPermission")
    private fun stopScan(ctx: Context) {
        val scanner = scanner(ctx) ?: return
        try {
            scanner.stopScan(resultsIntent(ctx))
        } catch (_: Exception) {
        }
    }

    // -------------------------------------------------------------------------
    // Sightings

    /** Android saw a room's tag: alert once per room, then rest. */
    fun onResults(context: Context, intent: Intent) {
        val ctx = context.applicationContext
        val error = intent.getIntExtra(BluetoothLeScanner.EXTRA_ERROR_CODE, 0)
        if (error != 0) {
            Log.w(TAG, "Room watch scan failed ($error)")
            return
        }
        val results: List<ScanResult> = (
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(BluetoothLeScanner.EXTRA_LIST_SCAN_RESULT, ScanResult::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra<ScanResult>(BluetoothLeScanner.EXTRA_LIST_SCAN_RESULT)
            }
            ) ?: return
        val prefs = prefs(ctx)
        if (!prefs.getBoolean(KEY_ENABLED, false)) {
            stopScan(ctx)
            return
        }
        val self = prefs.getInt(KEY_SELF, -1)
        val muted = muted(ctx)
        val known = known(ctx)
        val seen = seen(ctx)
        val now = System.currentTimeMillis()
        var changed = false
        for (r in results) {
            val data = r.scanRecord?.getManufacturerSpecificData(MANUFACTURER_ID) ?: continue
            if (data.size < 6 || data[0] != VERSION) continue
            val admin = (data[1].toInt() and 0xFF shl 16) or (data[2].toInt() and 0xFF shl 8) or (data[3].toInt() and 0xFF)
            val room = (data[4].toInt() and 0xFF shl 8) or (data[5].toInt() and 0xFF)
            if (admin == self || admin in muted) continue
            val key = "$admin:$room"
            if (seen.containsKey(key)) continue
            seen[key] = now
            changed = true
            if (!appVisible) notify(ctx, admin, known.optString(admin.toString()))
        }
        if (changed) saveSeen(ctx, seen)
        pause(ctx)
    }

    /**
     * An admin opened a room on this phone's Wi-Fi (a push, see
     * [RoomPushService]): alerted like a sighting over Bluetooth, under the
     * same rules, and once per room whichever way it arrives first.
     */
    fun onRoomPushed(context: Context, adminId: String, adminName: String, roomId: String, roomName: String) {
        val ctx = context.applicationContext
        if (adminId.isEmpty() || roomId.isEmpty()) return
        val prefs = prefs(ctx)
        val admin = adminTag(adminId)
        val skip = when {
            !prefs.getBoolean(KEY_ENABLED, false) -> "room alerts are off"
            admin == prefs.getInt(KEY_SELF, -1) -> "it's this phone's own room"
            admin in muted(ctx) -> "the admin is muted"
            else -> null
        }
        if (skip != null) {
            Log.i(TAG, "Room alert not shown: $skip")
            return
        }
        learn(ctx, admin, adminName)
        val seen = seen(ctx)
        val key = "$admin:${roomTag(roomId)}"
        if (seen.containsKey(key)) {
            Log.i(TAG, "Room alert not shown: already alerted for this room")
            return
        }
        seen[key] = System.currentTimeMillis()
        saveSeen(ctx, seen)
        if (appVisible) {
            // The app shows its own.
            Log.i(TAG, "Room alert not shown: the app is on screen")
            return
        }
        notify(ctx, admin, adminName.ifBlank { known(ctx).optString(admin.toString()) }, roomName, onWifi = true)
        Log.i(TAG, "Room alert shown")
    }

    /** The same tags as lib/core/room_watch.dart (32-bit FNV-1a of the UTF-8 bytes). */
    private fun fnv1a(s: String): Long {
        var h = 0x811c9dc5L
        for (b in s.toByteArray(Charsets.UTF_8)) {
            h = ((h xor (b.toLong() and 0xFF)) * 0x01000193L) and 0xFFFFFFFFL
        }
        return h
    }

    private fun adminTag(memberId: String): Int = (fnv1a(memberId) and 0xFFFFFF).toInt()

    private fun roomTag(roomId: String): Int = (fnv1a(roomId) and 0xFFFF).toInt()

    /** Rests the scan for [PAUSE_MS] after a sighting, then resumes it. */
    private fun pause(ctx: Context) {
        stopScan(ctx)
        prefs(ctx).edit().putLong(KEY_PAUSED_UNTIL, System.currentTimeMillis() + PAUSE_MS).apply()
        val alarms = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val at = SystemClock.elapsedRealtime() + PAUSE_MS
        val pi = alarmIntent(ctx, ACTION_RESUME, 1)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            alarms.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, at, pi)
        } else {
            alarms.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, at, pi)
        }
    }

    /**
     * "Priya is available", or without a name for an admin this phone hasn't
     * seen yet. [onWifi]: heard by push from the same Wi-Fi, rather than
     * over Bluetooth nearby.
     */
    private fun notify(ctx: Context, admin: Int, name: String, roomName: String = "", onWifi: Boolean = false) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && !nm.areNotificationsEnabled()) return
        ensureChannel(ctx)
        val open = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)?.let {
            PendingIntent.getActivity(ctx, admin, it, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(ctx, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(ctx).setPriority(Notification.PRIORITY_HIGH).setDefaults(Notification.DEFAULT_ALL)
        }
        val first = name.trim().split(Regex("\\s+")).firstOrNull()?.takeIf { it.isNotEmpty() }
        val where = if (onWifi) "on your Wi-Fi" else "near you"
        val room = roomName.trim()
        val notification = builder
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(if (first == null) "A room just opened $where" else "$first is available")
            .setContentText(
                when {
                    first == null -> "Tap to see who’s available and join the queue."
                    room.isNotEmpty() -> "“$room” just opened $where. Tap to join the queue."
                    else -> "They just opened a room $where. Tap to join the queue."
                }
            )
            .setContentIntent(open)
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_EVENT)
            .build()
        try {
            // One per admin: a newer room replaces the older alert.
            nm.notify(NOTIFICATION_BASE + (admin and 0x3FF), notification)
        } catch (e: SecurityException) {
            Log.w(TAG, "Not allowed to notify", e)
        }
    }

    // -------------------------------------------------------------------------
    // Alarms

    private fun alarmIntent(ctx: Context, action: String, code: Int): PendingIntent = PendingIntent.getBroadcast(
        ctx, code, Intent(ctx, RoomWatchReceiver::class.java).setAction(action),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    /**
     * Starts the scan again every 15 minutes or so (whenever the phone is
     * awake anyway), in case Android dropped it, e.g. Bluetooth was turned
     * off and on.
     */
    private fun scheduleRefresh(ctx: Context) {
        val alarms = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        alarms.setInexactRepeating(
            AlarmManager.ELAPSED_REALTIME,
            SystemClock.elapsedRealtime() + AlarmManager.INTERVAL_FIFTEEN_MINUTES,
            AlarmManager.INTERVAL_FIFTEEN_MINUTES,
            alarmIntent(ctx, ACTION_REFRESH, 2),
        )
    }

    private fun cancelAlarms(ctx: Context) {
        val alarms = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        alarms.cancel(alarmIntent(ctx, ACTION_RESUME, 1))
        alarms.cancel(alarmIntent(ctx, ACTION_REFRESH, 2))
    }

    // -------------------------------------------------------------------------
    // Storage

    private fun muted(ctx: Context): Set<Int> {
        val raw = prefs(ctx).getString(KEY_MUTED, null) ?: return emptySet()
        return try {
            val list = JSONArray(raw)
            (0 until list.length()).map { list.getInt(it) }.toSet()
        } catch (_: Exception) {
            emptySet()
        }
    }

    /** Admin names by tag, oldest first. */
    private fun known(ctx: Context): JSONObject = try {
        JSONObject(prefs(ctx).getString(KEY_KNOWN, null) ?: "{}")
    } catch (_: Exception) {
        JSONObject()
    }

    /** Rooms already told about, by "admin:room" tag, with when; older than a day dropped. */
    private fun seen(ctx: Context): MutableMap<String, Long> {
        val raw = prefs(ctx).getString(KEY_SEEN, null) ?: return mutableMapOf()
        val cutoff = System.currentTimeMillis() - SEEN_FOR_MS
        return try {
            val o = JSONObject(raw)
            val map = mutableMapOf<String, Long>()
            for (k in o.keys()) {
                val at = o.optLong(k)
                if (at > cutoff) map[k] = at
            }
            map
        } catch (_: Exception) {
            mutableMapOf()
        }
    }

    private fun saveSeen(ctx: Context, seen: Map<String, Long>) {
        val o = JSONObject()
        for ((k, v) in seen) o.put(k, v)
        prefs(ctx).edit().putString(KEY_SEEN, o.toString()).apply()
    }
}

/** Scan results and the watch's alarms. Not exported: only Android and the app send these. */
class RoomWatchReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            RoomWatch.ACTION_RESULTS -> RoomWatch.onResults(context, intent)
            RoomWatch.ACTION_RESUME -> RoomWatch.sync(context, force = true)
            RoomWatch.ACTION_REFRESH -> RoomWatch.sync(context)
        }
    }
}

/** Starts the watch again after a restart or an app update (Android drops it then). */
class RoomWatchBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED -> RoomWatch.sync(context, force = true)
        }
    }
}
