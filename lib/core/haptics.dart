import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Vibrations of a chosen length, for alerts that should be felt (over-time
/// reminders grow longer each minute; see [OverTime]).
abstract final class Haptics {
  static const _channel = MethodChannel('call_slot/haptics');

  /// One buzz of about [ms] milliseconds. Android vibrates for exactly that
  /// long; iOS has no such control, so it taps firmly for about as long.
  static Future<void> buzz(int ms) async {
    if (Platform.isAndroid) {
      try {
        final ok = await _channel.invokeMethod<bool>('vibrate', {'ms': ms});
        if (ok ?? false) return;
      } catch (e) {
        debugPrint('CallSlot: vibration unavailable ($e)');
      }
      await HapticFeedback.vibrate();
    } else if (Platform.isIOS) {
      final taps = (ms / 300).ceil().clamp(1, 10);
      for (var i = 0; i < taps; i++) {
        if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 150));
        await HapticFeedback.heavyImpact();
      }
    }
  }
}
