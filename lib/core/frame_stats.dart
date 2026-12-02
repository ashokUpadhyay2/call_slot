import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Developer aid for checking smoothness on a real phone: build with
/// `--dart-define=FRAME_STATS=true` (best in profile mode) and every two
/// seconds the app logs how many frames it drew and how long the UI and
/// raster threads took. Left out of normal builds entirely.
abstract final class FrameStats {
  static const bool enabled = bool.fromEnvironment('FRAME_STATS');

  static void start() {
    if (!enabled) return;
    final timings = <FrameTiming>[];
    SchedulerBinding.instance.addTimingsCallback(timings.addAll);
    final window = Stopwatch()..start();
    Timer.periodic(const Duration(seconds: 2), (_) {
      final seconds = window.elapsedMilliseconds / 1000;
      window.reset();
      if (timings.isEmpty) {
        debugPrint('FRAMES 0/s (idle)');
        return;
      }
      double ms(Duration d) => d.inMicroseconds / 1000;
      String stats(Iterable<double> values) {
        final v = values.toList()..sort();
        final avg = v.reduce((a, b) => a + b) / v.length;
        return 'avg ${avg.toStringAsFixed(1)} p90 ${v[min(v.length - 1, (v.length * 0.9).floor())].toStringAsFixed(1)} '
            'max ${v.last.toStringAsFixed(1)}';
      }

      final budget =
          1000 / PlatformDispatcher.instance.displays.first.refreshRate;
      final late = timings
          .where((f) => max(ms(f.buildDuration), ms(f.rasterDuration)) > budget)
          .length;
      debugPrint(
        'FRAMES ${(timings.length / seconds).toStringAsFixed(0)}/s '
        '| raster ${stats(timings.map((f) => ms(f.rasterDuration)))} '
        '| ui ${stats(timings.map((f) => ms(f.buildDuration)))} '
        '| over ${budget.toStringAsFixed(1)}ms: $late/${timings.length}',
      );
      timings.clear();
    });
  }
}
