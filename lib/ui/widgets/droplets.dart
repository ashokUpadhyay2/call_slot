import 'dart:math';

import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// A splash of glass droplets bursting outward with a touch of gravity.
class DropletBurstPainter extends CustomPainter {
  DropletBurstPainter(this.t, {this.origin, this.count = 18, this.spread = 1, this.seed = 7});

  /// 0 → 1 progress.
  final double t;
  final Offset? origin;
  final int count;
  final double spread;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    if (t <= 0 || t >= 1) return;
    final o = origin ?? size.center(Offset.zero);
    final rnd = Random(seed);
    final e = Curves.easeOutCubic.transform(t);
    for (var i = 0; i < count; i++) {
      final angle = rnd.nextDouble() * 2 * pi;
      final speed = (50 + rnd.nextDouble() * 130) * spread;
      final r0 = 2.0 + rnd.nextDouble() * 5;
      final pos = o + Offset(cos(angle), sin(angle)) * speed * e + Offset(0, 70 * t * t * spread);
      final r = r0 * (1 - t * 0.6);
      final alpha = (1 - t).clamp(0.0, 1.0);
      final rect = Rect.fromCircle(center: pos, radius: r);
      canvas.drawCircle(
        pos,
        r,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(-0.4, -0.4),
            colors: [
              Palette.mint.withValues(alpha: 0.95 * alpha),
              Palette.sage.withValues(alpha: 0.5 * alpha),
            ],
          ).createShader(rect),
      );
    }
  }

  @override
  bool shouldRepaint(covariant DropletBurstPainter old) => old.t != t;
}

/// Plays a one-shot droplet burst whenever [trigger] changes.
class DropletBurst extends StatefulWidget {
  const DropletBurst({super.key, required this.trigger, this.spread = 1.4, this.count = 22});
  final Object? trigger;
  final double spread;
  final int count;

  @override
  State<DropletBurst> createState() => _DropletBurstState();
}

class _DropletBurstState extends State<DropletBurst> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
  int _seed = 1;

  @override
  void initState() {
    super.initState();
    if (widget.trigger != null) _c.forward();
  }

  @override
  void didUpdateWidget(covariant DropletBurst oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.trigger != oldWidget.trigger && widget.trigger != null) {
      _seed++;
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) => CustomPaint(
            painter: DropletBurstPainter(_c.value, spread: widget.spread, count: widget.count, seed: _seed),
            size: Size.infinite,
          ),
        ),
      );
}
