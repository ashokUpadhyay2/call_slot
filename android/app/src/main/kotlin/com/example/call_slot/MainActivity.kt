package com.example.call_slot

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Keeps a hosted room reachable in the background (see HostingService
        // and lib/core/background_hosting.dart).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "call_slot/hosting")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> result.success(
                        HostingService.start(applicationContext, call.argument<String>("name").orEmpty())
                    )
                    "stop" -> {
                        HostingService.stop(applicationContext)
                        result.success(null)
                    }
                    "running" -> result.success(HostingService.running)
                    else -> result.notImplemented()
                }
            }
    }
}
