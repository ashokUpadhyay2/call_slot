import 'dart:math';

import 'package:flutter/widgets.dart';

import '../../theme/app_theme.dart';

/// Carries a floating copy of [child] from [from] to [to] (global rects)
/// along a gentle arc, above everything else, then removes it.
void flyBetween(
  OverlayState overlay, {
  required Rect from,
  required Rect to,
  required Widget child,
  Duration duration = const Duration(milliseconds: 900),
  VoidCallback? onArrive,
}) {
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _Flight(
      from: from,
      to: to,
      duration: duration,
      onDone: () {
        entry.remove();
        onArrive?.call();
      },
      child: child,
    ),
  );
  overlay.insert(entry);
}

class _Flight extends StatefulWidget {
  const _Flight({
    required this.from,
    required this.to,
    required this.duration,
    required this.onDone,
    required this.child,
  });

  final Rect from;
  final Rect to;
  final Duration duration;
  final VoidCallback onDone;
  final Widget child;

  @override
  State<_Flight> createState() => _FlightState();
}

class _FlightState extends State<_Flight> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: widget.duration)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) widget.onDone();
    })
    ..forward();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  static Offset _bezier(Offset a, Offset ctrl, Offset b, double t) {
    final u = 1 - t;
    return a * (u * u) + ctrl * (2 * u * t) + b * (t * t);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (context, child) {
          final t = Curves.easeInOutCubic.transform(_c.value);
          final a = widget.from.center;
          final b = widget.to.center;
          // Lift a little, swing across to the target's column, then drop in.
          final ctrl = Offset(b.dx, a.dy - 30);
          final c = _bezier(a, ctrl, b, t);
          final w = _lerp(widget.from.width, widget.to.width, t);
          final h = _lerp(widget.from.height, widget.to.height, t);
          final lift = sin(pi * t);
          final fade = _c.value < 0.82 ? 1.0 : 1 - (_c.value - 0.82) / 0.18;
          return Positioned(
            left: c.dx - w / 2,
            top: c.dy - h / 2,
            width: w,
            height: h,
            child: IgnorePointer(
              child: Opacity(
                opacity: fade.clamp(0.0, 1.0),
                child: Transform.rotate(
                  angle: 0.05 * lift,
                  child: Transform.scale(scale: 1 + 0.08 * lift, child: child),
                ),
              ),
            ),
          );
        },
        // Overlay entries sit outside the app's text theme.
        child: DefaultTextStyle(
          style: TextStyle(decoration: TextDecoration.none, color: Palette.mint, fontSize: 15),
          child: widget.child,
        ),
      );
}

double _lerp(double a, double b, double t) => a + (b - a) * t;
