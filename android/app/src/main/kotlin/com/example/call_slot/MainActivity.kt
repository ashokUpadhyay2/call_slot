package com.example.call_slot

import android.bluetooth.BluetoothAdapter
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    /** A room is being hosted from this screen's Flutter engine. */
    private var hosting = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Keeps a hosted room reachable in the background (see HostingService
        // and lib/core/background_hosting.dart).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "call_slot/hosting")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        hosting = true
                        result.success(HostingService.start(applicationContext, call.argument<String>("name").orEmpty()))
                    }
                    "stop" -> {
                        hosting = false
                        HostingService.stop(applicationContext)
                        result.success(null)
                    }
                    "running" -> result.success(HostingService.running)
                    "batteryRestricted" -> result.success(!ignoringBatteryOptimizations())
                    "askUnrestricted" -> result.success(askToIgnoreBatteryOptimizations())
                    "openSettings" -> result.success(openSettings(call.argument<String>("which").orEmpty()))
                    else -> result.notImplemented()
                }
            }
        // Alerts when a followed admin opens a room nearby (see RoomWatch and
        // lib/core/room_watch.dart).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "call_slot/watch")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "configure" -> {
                        RoomWatch.configure(
                            applicationContext,
                            call.argument<Boolean>("enabled") ?: false,
                            call.argument<Int>("self") ?: -1,
                            call.argument<List<Int>>("muted").orEmpty(),
                        )
                        result.success(null)
                    }
                    "learn" -> {
                        val tag = call.argument<Int>("tag")
                        if (tag != null) RoomWatch.learn(applicationContext, tag, call.argument<String>("name").orEmpty())
                        result.success(null)
                    }
                    "markSeen" -> {
                        call.argument<String>("key")?.let { RoomWatch.markSeen(applicationContext, it) }
                        result.success(null)
                    }
                    "health" -> result.success(RoomWatch.health(applicationContext))
                    else -> result.notImplemented()
                }
            }
        // Vibrations of a set length, e.g. the over-time reminders that grow
        // longer each minute (see lib/core/haptics.dart).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "call_slot/haptics")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "vibrate" -> result.success(vibrate((call.argument<Int>("ms") ?: 0).toLong()))
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * The app's screen is going for good (swiped away, or closed) while it
     * hosts a room. The room lived in this screen's Flutter engine, so it's
     * gone; but Android keeps the process a while, and the Bluetooth plugin
     * leaves the room's advertising and GATT server running in it. Guests,
     * and this phone when the app opens again, would find a room that never
     * answers. Ending the process takes all of that down; the app offers to
     * resume the room on next launch.
     */
    override fun onDestroy() {
        val wasHosting = hosting
        super.onDestroy()
        if (wasHosting && isFinishing && !isChangingConfigurations) {
            HostingService.stop(applicationContext)
            // A moment for anything saved to reach the disk.
            Handler(Looper.getMainLooper()).postDelayed({ Process.killProcess(Process.myPid()) }, 400)
        }
    }

    /** One buzz of [ms] milliseconds. False if this phone can't vibrate. */
    private fun vibrate(ms: Long): Boolean {
        if (ms <= 0) return false
        val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }
        if (vibrator == null || !vibrator.hasVibrator()) return false
        // As a notification would: felt with touch vibration turned off, and
        // quiet when the phone is set to silent.
        val usage = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION_EVENT)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            @Suppress("DEPRECATION")
            vibrator.vibrate(VibrationEffect.createOneShot(ms, VibrationEffect.DEFAULT_AMPLITUDE), usage)
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(ms, usage)
        }
        return true
    }

    override fun onResume() {
        super.onResume()
        RoomWatch.appVisible = true
        RoomWatch.ensure(applicationContext)
    }

    override fun onPause() {
        RoomWatch.appVisible = false
        super.onPause()
    }

    /**
     * Where an admin turns on what makes their room visible: "wifi" (the
     * quick panel where there is one) or "bluetooth" (Android's "turn on
     * Bluetooth?" prompt). True if something was shown.
     */
    private fun openSettings(which: String): Boolean {
        val intents = when (which) {
            "wifi" -> listOfNotNull(
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) Intent(Settings.Panel.ACTION_WIFI) else null,
                Intent(Settings.ACTION_WIFI_SETTINGS),
            )
            "bluetooth" -> listOf(
                Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE),
                Intent(Settings.ACTION_BLUETOOTH_SETTINGS),
            )
            else -> emptyList()
        }
        for (intent in intents) {
            try {
                startActivity(intent)
                return true
            } catch (_: Exception) {
                // Not allowed or not on this phone: try the next.
            }
        }
        return false
    }

    private fun ignoringBatteryOptimizations(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val power = getSystemService(Context.POWER_SERVICE) as PowerManager
        return power.isIgnoringBatteryOptimizations(packageName)
    }

    /**
     * Some phones (OnePlus, Xiaomi, Oppo, …) close background apps to save
     * battery even while a foreground service runs. Shows the system prompt to
     * let Call Slot run unrestricted. True if a screen was shown.
     */
    private fun askToIgnoreBatteryOptimizations(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
        return try {
            startActivity(
                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                    .setData(Uri.parse("package:$packageName")),
            )
            true
        } catch (e: Exception) {
            // Some phones hide that prompt; fall back to the battery list.
            try {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                true
            } catch (_: Exception) {
                false
            }
        }
    }
}
