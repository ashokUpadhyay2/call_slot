import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState;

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

  /// Whether Android may still close the app in the background to save
  /// battery. Some phones (OnePlus, Xiaomi, …) do that even while the
  /// hosting service runs.
  static Future<bool> batteryRestricted() async {
    try {
      return await _channel.invokeMethod<bool>('batteryRestricted') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Shows Android's "Let app always run in background?" prompt and waits
  /// until the person is back in the app (so the next prompt doesn't land
  /// on top of it).
  static Future<void> askToRunUnrestricted() async {
    var away = false;
    final back = Completer<void>();
    final listener = AppLifecycleListener(onStateChange: (s) {
      if (s != AppLifecycleState.resumed) {
        away = true;
      } else if (away && !back.isCompleted) {
        back.complete();
      }
    });
    try {
      final shown = await _channel.invokeMethod<bool>('askUnrestricted') ?? false;
      if (shown) await back.future.timeout(const Duration(minutes: 2), onTimeout: () {});
    } on MissingPluginException {
      // Not on this platform.
    } catch (e) {
      debugPrint('CallSlot: couldn’t open the battery settings ($e)');
    } finally {
      listener.dispose();
    }
  }

  /// Where the admin turns on Wi-Fi (Android's quick panel) or Bluetooth
  /// (the "turn on Bluetooth?" prompt), so guests can find the room.
  static Future<void> openWifiSettings() => _openSettings('wifi');
  static Future<void> turnOnBluetooth() => _openSettings('bluetooth');

  static Future<void> _openSettings(String which) async {
    try {
      await _channel.invokeMethod<bool>('openSettings', {'which': which});
    } on MissingPluginException {
      // Not on this platform.
    } catch (e) {
      debugPrint('CallSlot: couldn’t open $which settings ($e)');
    }
  }
}
