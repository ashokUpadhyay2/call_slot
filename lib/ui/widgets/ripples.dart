import 'dart:math';

import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import 'liquid_background.dart';

/// Concentric rings spreading like a drop hitting water.
///
/// Runs on the shared 30 fps [AmbientClock] in its own layer: the rings move
/// slowly enough that a full-rate controller would only add redraws.
class Ripples extends StatelessWidget {
  const Ripples({
    super.key,
    required this.size,
    this.child,
    this.count = 4,
    this.period = const Duration(milliseconds: 3200),
    this.intensity = 1,
  });

  final double size;
  final Widget? child;
  final int count;
  final Duration period;
  final double intensity;

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(child: AmbientPaint(painter: _RipplePainter(period, count, intensity))),
            ?child,
          ],
        ),
      );
}

class _RipplePainter extends CustomPainter {
  _RipplePainter(this.period, this.count, this.intensity) : super(repaint: AmbientClock.instance);
  final Duration period;
  final int count;
  final double intensity;

  @override
  void paint(Canvas canvas, Size size) {
    final a = AmbientClock.instance.phase(period);
    final c = size.center(Offset.zero);
    final maxR = size.width / 2;
    final minR = maxR * 0.28;
    for (var i = 0; i < count; i++) {
      final t = (a + i / count) % 1.0;
      final r = minR + (maxR - minR) * Curves.easeOutCubic.transform(t);
      final fade = pow(1 - t, 1.6).toDouble();
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1 + 2.2 * (1 - t)
          ..color = Palette.mint.withValues(alpha: 0.42 * fade * intensity),
      );
      canvas.drawCircle(
        c,
        r,
        Paint()..color = Palette.sage.withValues(alpha: 0.05 * fade * intensity),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RipplePainter old) =>
      old.period != period || old.count != count || old.intensity != intensity;
}
