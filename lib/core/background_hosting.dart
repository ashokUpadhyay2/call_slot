import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps a room this device hosts reachable while the app is in the
/// background, so guests can still find and join it.
///
/// Android: a foreground service (with an ongoing "… is open" notification)
/// keeps the app's process, CPU and Wi-Fi awake until the room closes.
/// Other platforms don't implement this yet: [isRunning] stays false there,
/// and the room pauses while the app is in the background.
class BackgroundHosting {
  BackgroundHosting._();

  static const _channel = MethodChannel('call_slot/hosting');

  /// Call while the app is in the foreground (when the room opens).
  static Future<void> start(String roomName) async {
    try {
      final ok = await _channel.invokeMethod<bool>('start', {'name': roomName});
      if (ok != true) debugPrint('CallSlot: the room can’t stay open in the background');
    } on MissingPluginException {
      // Not supported on this platform (or in tests).
    } catch (e) {
      debugPrint('CallSlot: background hosting unavailable ($e)');
    }
  }

  static Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      // Nothing was started.
    } catch (e) {
      debugPrint('CallSlot: couldn’t stop background hosting ($e)');
    }
  }

  /// Whether the room is being kept up in the background right now.
  static Future<bool> isRunning() async {
    try {
      return await _channel.invokeMethod<bool>('running') ?? false;
    } catch (_) {
      return false;
    }
  }
}
